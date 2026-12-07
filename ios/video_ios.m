// Player do iOS: AVPlayer -> AVPlayerItemVideoOutput -> textura GL.
//
// POR QUE TEXTURA E NAO UMA AVPlayerLayer POR BAIXO: no webOS o video vive num
// plano de hardware atras da superficie GL, que abre um furo transparente. No
// iOS isso exigiria uma CAEAGLLayer com alfa e uma camada de video irma por
// baixo — frágil, e o app JA tem o caminho certo: no Windows o libmpv renderiza
// numa textura e gfx_furo*() a desenha no lugar do furo (video_gl_tex). Aqui o
// AVPlayer entrega os quadros em CVPixelBuffer e o cache de texturas do
// CoreVideo os expoe ao GL sem copia.
//
// O QUE O AVPLAYER NAO TOCA: MKV, AVI, WebM e boa parte dos "remux" de addon.
// Ele le MP4/MOV/M4V, HLS e alguns TS. Quando a fonte nao e suportada o item
// falha com erro de formato e o app recebe NVIOS_FALHOU com um texto claro; nao
// ha como contornar isto dentro do AVFoundation.
//
// Tudo roda no fio principal (ver video_ios.h).
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>
#import <QuartzCore/QuartzCore.h>
#import <OpenGLES/EAGL.h>
#import <OpenGLES/ES2/gl.h>
#import <OpenGLES/ES2/glext.h>

#include <math.h>
#include <stdio.h>
#include <string.h>

#include "video_ios.h"

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

// ------------------------------------------------------------------ estado
static AVPlayer *gPlayer;
static AVPlayerItem *gItem;
static AVPlayerItemVideoOutput *gSaida;
static AVPlayerItemLegibleOutput *gLegSaida;
static NSMutableArray *gObservadores;
static NSString *gLegTexto;            // fala em vigor, nil = nenhuma

static CVOpenGLESTextureCacheRef gCache;
static EAGLContext *gCacheCtx;          // contexto com que o cache foi criado
static CVOpenGLESTextureRef gTexCv;     // textura viva (precisa ficar retida)
static CVPixelBufferRef gUltimoBuf;     // buffer dono da textura viva
static GLuint gTexNome;
static int gLarg, gAlt;                 // tamanho do ultimo quadro recebido

static int gEstado = NVIOS_PARADO;
static int gPausado;
static double gVolume = 1.0;
static double gVel = 1.0;
static char gErro[160];
static BOOL gSessaoAudio;
static BOOL gLogCacheFalha;

static void copiar(char *dst, size_t n, NSString *s) {
  if (!dst || !n) return;
  dst[0] = 0;
  if (!s) return;
  const char *u = [s UTF8String];
  if (u) snprintf(dst, n, "%s", u);
}

// ------------------------------------------------------------ legendas (texto)
@interface NvLegendas : NSObject <AVPlayerItemLegibleOutputPushDelegate>
@end
@implementation NvLegendas
- (void)legibleOutput:(AVPlayerItemLegibleOutput *)output
    didOutputAttributedStrings:(NSArray<NSAttributedString *> *)strings
           nativeSampleBuffers:(NSArray *)nativeSamples
                   forItemTime:(CMTime)itemTime {
  (void)nativeSamples; (void)itemTime;
  if (output != gLegSaida) return;   // callback ja enfileirado do item anterior
  NSMutableString *t = [NSMutableString string];
  for (NSAttributedString *a in strings) {
    if (t.length) [t appendString:@"\n"];
    [t appendString:a.string];
  }
  // Lista vazia = a fala acabou.
  gLegTexto = t.length ? [t copy] : nil;
}
@end
static NvLegendas *gLegDelegado;

// ------------------------------------------------------------------ erros
static NSInteger codigoInterno(NSError *e) {
  NSError *u = e.userInfo[NSUnderlyingErrorKey];
  return u ? u.code : 0;
}

static void falhar(NSError *e) {
  gEstado = NVIOS_FALHOU;
  NSInteger c = e ? e.code : 0, ci = codigoInterno(e);
  // -11828 formato nao reconhecido, -11833 decodificador nao encontrado,
  // -11853 falha ao interpretar; -11800 generico com -12847 "formato nao suportado".
  BOOL formato = (c == -11828 || c == -11833 || c == -11853 || ci == -12847 || ci == -12842);
  if (formato) {
    snprintf(gErro, sizeof gErro,
             "This format is not supported by the iPhone player (common with MKV files). "
             "Try an MP4 or HLS source.");
  } else {
    NSString *d = e.localizedDescription ?: @"unknown error";
    snprintf(gErro, sizeof gErro, "Playback failed: %s", [d UTF8String]);
  }
  // snprintf pode cortar um caractere UTF-8 ao meio: descarta o pedaco incompleto.
  { size_t n = strlen(gErro);
    if (n == sizeof gErro - 1) {
      size_t i = n;
      while (i && ((unsigned char)gErro[i - 1] & 0xC0) == 0x80) i--;   // pula continuacoes
      if (i) {
        unsigned char lead = (unsigned char)gErro[i - 1];
        size_t need = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1;
        if (n - (i - 1) < need) gErro[i - 1] = 0;
      }
    } }
  printf("[video-ios] falhou code=%ld interno=%ld %s\n", (long)c, (long)ci, gErro);
  fflush(stdout);
}

// ---------------------------------------------------------------- ciclo
static void liberarTextura(void) {
  if (gTexCv) { CFRelease(gTexCv); gTexCv = NULL; }
  if (gUltimoBuf) { CVPixelBufferRelease(gUltimoBuf); gUltimoBuf = NULL; }
  gTexNome = 0;
  if (gCache) CVOpenGLESTextureCacheFlush(gCache, 0);
}

static void fecharFonte(void) {
  for (id o in gObservadores) [[NSNotificationCenter defaultCenter] removeObserver:o];
  [gObservadores removeAllObjects];
  if (gPlayer) {
    [gPlayer pause];
    [gPlayer replaceCurrentItemWithItem:nil];
  }
  if (gItem) {
    if (gSaida) [gItem removeOutput:gSaida];
    if (gLegSaida) [gItem removeOutput:gLegSaida];
  }
  gSaida = nil; gLegSaida = nil; gItem = nil; gPlayer = nil;
  gLegTexto = nil;
  liberarTextura();
  gLarg = gAlt = 0;
}

static NSURL *urlDe(const char *url) {
  NSString *s = [NSString stringWithUTF8String:url];
  if (!s) return nil;
  if (s.length && [s characterAtIndex:0] == '/') return [NSURL fileURLWithPath:s];
  NSURL *u = [NSURL URLWithString:s];
  if (u) return u;
  // Espacos e acentos soltos: codifica o que falta SEM tocar nos %XX ja presentes.
  NSMutableCharacterSet *ok = [[NSCharacterSet alphanumericCharacterSet] mutableCopy];
  [ok addCharactersInString:@"-._~:/?#[]@!$&'()*+,;=%"];
  NSString *e = [s stringByAddingPercentEncodingWithAllowedCharacters:ok];
  return e ? [NSURL URLWithString:e] : nil;
}

static NSDictionary *cabecalhosDe(const char *cabs) {
  if (!cabs || !*cabs) return nil;
  NSMutableDictionary *d = [NSMutableDictionary dictionary];
  NSString *tudo = [NSString stringWithUTF8String:cabs];
  for (NSString *linha in [tudo componentsSeparatedByCharactersInSet:
                           [NSCharacterSet newlineCharacterSet]]) {
    NSRange r = [linha rangeOfString:@":"];
    if (r.location == NSNotFound || r.location == 0) continue;
    NSString *k = [[linha substringToIndex:r.location]
                   stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSString *v = [[linha substringFromIndex:r.location + 1]
                   stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if (k.length) d[k] = v;
  }
  return d.count ? d : nil;
}

int nvios_abrir(const char *url, const char *cabs) {
  @autoreleasepool {
    fecharFonte();
    gErro[0] = 0; gPausado = 0;
    if (!url || !*url) { gEstado = NVIOS_FALHOU; snprintf(gErro, sizeof gErro, "URL vazia"); return 0; }
    NSURL *u = urlDe(url);
    if (!u) { gEstado = NVIOS_FALHOU; snprintf(gErro, sizeof gErro, "URL invalida"); return 0; }

    if (!gSessaoAudio) {
      AVAudioSession *as = [AVAudioSession sharedInstance];
      NSError *err = nil;
      // Playback: toca com o interruptor de silencio ligado, como qualquer player.
      [as setCategory:AVAudioSessionCategoryPlayback
                 mode:AVAudioSessionModeMoviePlayback
              options:0
                error:&err];
      [as setActive:YES error:&err];
      gSessaoAudio = YES;
    }

    NSMutableDictionary *opt = [NSMutableDictionary dictionary];
    NSDictionary *h = cabecalhosDe(cabs);
    // A chave nao e publica no SDK, mas e a que o AVFoundation le (User-Agent,
    // Referer, Authorization dos addons passam por aqui).
    NSString *ua = h[@"User-Agent"];
    if (ua) {
      // O AVFoundation nao respeita o User-Agent dentro do dicionario de cabecalhos;
      // a chave propria existe a partir do iOS 16.
      NSMutableDictionary *h2 = [h mutableCopy];
      [h2 removeObjectForKey:@"User-Agent"];
      h = h2.count ? h2 : nil;
      if (@available(iOS 16.0, *)) opt[AVURLAssetHTTPUserAgentKey] = ua;
    }
    if (h) opt[@"AVURLAssetHTTPHeaderFieldsKey"] = h;

    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:u options:opt];
    gItem = [AVPlayerItem playerItemWithAsset:asset];
    gItem.audioTimePitchAlgorithm = AVAudioTimePitchAlgorithmSpectral;

    NSDictionary *attrs = @{
      (__bridge id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
      (__bridge id)kCVPixelBufferOpenGLESCompatibilityKey: @YES,
      (__bridge id)kCVPixelBufferIOSurfacePropertiesKey: @{},
    };
    gSaida = [[AVPlayerItemVideoOutput alloc] initWithPixelBufferAttributes:attrs];
    [gItem addOutput:gSaida];

    // Texto das legendas embutidas (o app as desenha: video_legenda_nativa).
    gLegDelegado = gLegDelegado ?: [[NvLegendas alloc] init];
    gLegSaida = [[AVPlayerItemLegibleOutput alloc] initWithMediaSubtypesForNativeRepresentation:@[]];
    gLegSaida.suppressesPlayerRendering = YES;
    [gLegSaida setDelegate:gLegDelegado queue:dispatch_get_main_queue()];
    [gItem addOutput:gLegSaida];

    gPlayer = [AVPlayer playerWithPlayerItem:gItem];
    gPlayer.volume = (float)gVolume;
    gPlayer.allowsExternalPlayback = NO;

    if (!gObservadores) gObservadores = [NSMutableArray array];
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [gObservadores addObject:
      [nc addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
                      object:gItem queue:[NSOperationQueue mainQueue]
                  usingBlock:^(NSNotification *n) {
                    if (n.object != gItem) return;   // aviso atrasado do item anterior
                    gEstado = NVIOS_TERMINOU;
                  }]];
    [gObservadores addObject:
      [nc addObserverForName:AVPlayerItemFailedToPlayToEndTimeNotification
                      object:gItem queue:[NSOperationQueue mainQueue]
                  usingBlock:^(NSNotification *n) {
                    if (n.object != gItem) return;
                    falhar(n.userInfo[AVPlayerItemFailedToPlayToEndTimeErrorKey]);
                  }]];

    gEstado = NVIOS_ABRINDO;
    [gPlayer play];
    if (gVel != 1.0) gPlayer.rate = (float)gVel;
    printf("[video-ios] abrindo %s://%s/...\n", u.scheme.UTF8String ?: "?", u.host.UTF8String ?: "");   // sem caminho nem query: ha tokens
    fflush(stdout);
    return 1;
  }
}

void nvios_parar(void) {
  @autoreleasepool { fecharFonte(); }
  gEstado = NVIOS_PARADO;
  gPausado = 0;
}

void nvios_encerrar(void) {
  nvios_parar();
  if (gCache) { CFRelease(gCache); gCache = NULL; }
  gCacheCtx = nil;
}

void nvios_pausar(int p) {
  gPausado = p ? 1 : 0;
  if (!gPlayer) return;
  if (gPausado) {
    [gPlayer pause];
  } else {
    [gPlayer play];
    if (gVel != 1.0) gPlayer.rate = (float)gVel;
  }
}

void nvios_buscar(double s) {
  if (!gPlayer) return;
  if (s < 0) s = 0;
  CMTime alvo = CMTimeMakeWithSeconds(s, 600);
  CMTime tol = CMTimeMakeWithSeconds(0.5, 600);   // exato demais deixa o arrasto lento
  gLegTexto = nil;
  if (gEstado == NVIOS_TERMINOU) gEstado = NVIOS_PRONTO;
  [gPlayer seekToTime:alvo toleranceBefore:tol toleranceAfter:tol
    completionHandler:^(BOOL ok) {
      (void)ok;
      dispatch_async(dispatch_get_main_queue(), ^{
        // Depois do fim o AVPlayer fica parado: retoma se a pessoa nao pausou.
        if (gPlayer && !gPausado) {
          [gPlayer play];
          if (gVel != 1.0) gPlayer.rate = (float)gVel;
        }
      });
    }];
}

void nvios_volume(int pct) {
  gVolume = pct < 0 ? 0.0 : (pct > 100 ? 1.0 : pct / 100.0);
  if (gPlayer) gPlayer.volume = (float)gVolume;
}

void nvios_velocidade(double taxa) {
  gVel = taxa > 0.0 ? taxa : 1.0;
  if (gPlayer && !gPausado && gEstado != NVIOS_PARADO) gPlayer.rate = (float)gVel;
}

// ------------------------------------------------------------------ estado
void nvios_estado(NvIosEstado *e) {
  memset(e, 0, sizeof *e);
  if (gPlayer && gItem) {
    AVPlayerItemStatus st = gItem.status;
    if (st == AVPlayerItemStatusFailed && gEstado != NVIOS_FALHOU) {
      falhar(gItem.error);
    } else if (gEstado == NVIOS_ABRINDO && st == AVPlayerItemStatusReadyToPlay) {
      gEstado = NVIOS_PRONTO;
    }
  }
  e->estado = gEstado;
  e->pausado = gPausado;
  // O iOS pode pausar sozinho (ligacao, Siri, fone desconectado): sem isto a UI
  // mostraria "tocando" sobre um quadro parado.
  if (gEstado == NVIOS_PRONTO && !gPausado && gPlayer &&
      gPlayer.timeControlStatus == AVPlayerTimeControlStatusPaused) e->pausado = 1;
  if (gEstado == NVIOS_FALHOU) snprintf(e->erro, sizeof e->erro, "%s", gErro);
  if (!gPlayer || !gItem) { e->larg = gLarg; e->alt = gAlt; return; }

  double pos = CMTimeGetSeconds(gPlayer.currentTime);
  if (!isfinite(pos) || pos < 0) pos = 0;
  CMTime d = gItem.duration;
  double dur = CMTIME_IS_NUMERIC(d) ? CMTimeGetSeconds(d) : 0;   // ao vivo = indefinida
  if (!isfinite(dur) || dur < 0) dur = 0;
  e->pos = pos;
  e->dur = dur;

  double fim = pos;
  for (NSValue *v in gItem.loadedTimeRanges) {
    CMTimeRange r = v.CMTimeRangeValue;
    double a = CMTimeGetSeconds(r.start), b = a + CMTimeGetSeconds(r.duration);
    if (isfinite(a) && isfinite(b) && pos >= a - 0.5 && pos <= b + 0.5) { fim = b; break; }
  }
  e->bufferFim = fim;

  e->bufferando = (!gPausado && gEstado == NVIOS_PRONTO &&
                   gPlayer.timeControlStatus == AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate) ? 1 : 0;

  CGSize ps = gItem.presentationSize;
  if (ps.width > 0 && ps.height > 0) { e->larg = (int)lround(ps.width); e->alt = (int)lround(ps.height); }
  else { e->larg = gLarg; e->alt = gAlt; }
}

// ------------------------------------------------------------------ faixas
static AVMediaSelectionGroup *grupo(int legenda) {
  if (!gItem || gEstado < NVIOS_PRONTO) return nil;
  return [gItem.asset mediaSelectionGroupForMediaCharacteristic:
          legenda ? AVMediaCharacteristicLegible : AVMediaCharacteristicAudible];
}

int nvios_n_faixas(int legenda) {
  AVMediaSelectionGroup *g = grupo(legenda);
  NSUInteger n = g ? g.options.count : 0;
  return (int)(n > 64 ? 64 : n);
}

int nvios_faixa(int legenda, int i, char *idioma, size_t ni, char *nome, size_t nn) {
  AVMediaSelectionGroup *g = grupo(legenda);
  if (!g || i < 0 || (NSUInteger)i >= g.options.count) return 0;
  AVMediaSelectionOption *o = g.options[(NSUInteger)i];
  copiar(idioma, ni, o.locale.languageCode);
  copiar(nome, nn, o.displayName);
  return 1;
}

int nvios_faixa_atual(int legenda) {
  AVMediaSelectionGroup *g = grupo(legenda);
  if (!g || !gItem) return legenda ? -1 : 0;
  AVMediaSelectionOption *o = [gItem selectedMediaOptionInMediaSelectionGroup:g];
  if (!o) return legenda ? -1 : 0;
  NSUInteger k = [g.options indexOfObject:o];
  return k == NSNotFound ? (legenda ? -1 : 0) : (int)k;
}

void nvios_escolher_faixa(int legenda, int i) {
  AVMediaSelectionGroup *g = grupo(legenda);
  if (!g || !gItem) return;
  if (i < 0) {
    if (legenda) { [gItem selectMediaOption:nil inMediaSelectionGroup:g]; gLegTexto = nil; }
    return;
  }
  if ((NSUInteger)i >= g.options.count) return;
  [gItem selectMediaOption:g.options[(NSUInteger)i] inMediaSelectionGroup:g];
  if (legenda) gLegTexto = nil;
}

int nvios_legenda_texto(char *dst, int tam) {
  if (!dst || tam <= 0) return 0;
  dst[0] = 0;
  if (!gLegTexto.length) return 0;
  copiar(dst, (size_t)tam, gLegTexto);
  return dst[0] ? 1 : 0;
}

// ------------------------------------------------------------ textura GL
int nvios_gl_preparar(void) {
  if (!gSaida || (gEstado != NVIOS_PRONTO && gEstado != NVIOS_TERMINOU)) return 0;

  CMTime t = [gSaida itemTimeForHostTime:CACurrentMediaTime()];
  if (![gSaida hasNewPixelBufferForItemTime:t]) return 0;   // pausado/sem quadro novo: mantem o atual
  CVPixelBufferRef pb = [gSaida copyPixelBufferForItemTime:t itemTimeForDisplay:NULL];
  if (!pb) return 0;

  EAGLContext *ctx = [EAGLContext currentContext];
  if (!ctx) { CVPixelBufferRelease(pb); return 0; }
  if (gCache && gCacheCtx != ctx) {          // o SDL recriou o contexto
    liberarTextura();
    CFRelease(gCache); gCache = NULL;
    gCacheCtx = nil;
  }
  if (!gCache) {
    CVReturn r = CVOpenGLESTextureCacheCreate(kCFAllocatorDefault, NULL, ctx, NULL, &gCache);
    if (r != kCVReturnSuccess || !gCache) {
      if (!gLogCacheFalha) { printf("[video-ios] cache de texturas falhou (%d)\n", (int)r); fflush(stdout); gLogCacheFalha = YES; }
      gCache = NULL;
      CVPixelBufferRelease(pb);
      return 0;
    }
    gCacheCtx = ctx;
  }

  // A textura anterior so pode sair depois de a nova existir? Nao: o cache a
  // reaproveita por buffer; liberar antes evita acumular quadros retidos.
  if (gTexCv) { CFRelease(gTexCv); gTexCv = NULL; }
  if (gUltimoBuf) { CVPixelBufferRelease(gUltimoBuf); gUltimoBuf = NULL; }
  CVOpenGLESTextureCacheFlush(gCache, 0);

  size_t w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb);
  CVOpenGLESTextureRef tex = NULL;
  glActiveTexture(GL_TEXTURE0);
  CVReturn r = CVOpenGLESTextureCacheCreateTextureFromImage(
      kCFAllocatorDefault, gCache, pb, NULL, GL_TEXTURE_2D, GL_RGBA,
      (GLsizei)w, (GLsizei)h, GL_BGRA_EXT, GL_UNSIGNED_BYTE, 0, &tex);
  if (r != kCVReturnSuccess || !tex) {
    if (!gLogCacheFalha) { printf("[video-ios] textura do quadro falhou (%d)\n", (int)r); fflush(stdout); gLogCacheFalha = YES; }
    CVPixelBufferRelease(pb);
    return 1;   // glActiveTexture ja mexeu no estado: o chamador restaura
  }
  gTexCv = tex;
  gUltimoBuf = pb;
  gTexNome = CVOpenGLESTextureGetName(tex);
  glBindTexture(CVOpenGLESTextureGetTarget(tex), gTexNome);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  gLarg = (int)w; gAlt = (int)h;
  return 1;
}

unsigned nvios_gl_tex(void) {
  return (gTexCv && (gEstado == NVIOS_PRONTO || gEstado == NVIOS_TERMINOU)) ? (unsigned)gTexNome : 0u;
}
