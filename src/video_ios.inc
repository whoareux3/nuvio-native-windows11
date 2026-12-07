// Backend de video do iOS. INCLUIDO por video.c (ramo NV_IOS), nao compilado
// sozinho: precisa de urlAtual, dtsEstado e dos tipos de video.h.
//
// Mesmo contrato do ramo libmpv do Windows (o app desenha a textura no furo:
// video_gl_preparar / video_gl_tex), com o AVPlayer por baixo. A parte
// Objective-C esta em ios/video_ios.m; aqui so a traducao para video_*().
//
// LIMITES conhecidos, todos do AVFoundation e nao do app:
//  - nao le MKV/AVI/WebM (falha com texto claro em video_erro_texto);
//  - nao recorta a fonte (video_recorte_fonte() = 0: so encaixa e estica);
//  - legenda externa de addon (.srt/.vtt) nao e carregada; as embutidas
//    (mov_text, WebVTT/CEA do HLS) saem por video_legenda_nativa().
#include "gl_compat.h"
#include "video_ios.h"

// Ganchos das capturas/testes, como nos outros ramos desktop.
static VideoSimulacao SIM;
void video_simular(const VideoSimulacao *s) {
  if (s) SIM = *s; else memset(&SIM, 0, sizeof SIM);
  dtsEstado = SIM.dts;
}

static NvIosEstado iosSt;           // ultimo retrato do player (video_bombear)
static int iosAtivo, iosIniciando, iosPronto, iosFalhou, iosTerminou, iosPausado;
static int iosBuf;
static unsigned iosBufDesde;
static char iosCabs[2048];
static char iosErro[160];
static int iosVel = VEL_NORMAL;
static VideoFaixa iosAudios[NV_FAIXA_MAX], iosLegs[NV_FAIXA_MAX];
static int iosNAudio, iosNLeg;

static void iosZerar(void) {
  iosAtivo = iosIniciando = iosPronto = iosFalhou = iosTerminou = iosPausado = 0;
  iosBuf = 0; iosBufDesde = 0;
  iosErro[0] = 0;
  iosNAudio = iosNLeg = 0;
  memset(&iosSt, 0, sizeof iosSt);
}

static void iosLerFaixas(void) {
  int k, n;
  for (k = 0; k < 2; k++) {
    VideoFaixa *dst = k ? iosLegs : iosAudios;
    n = nvios_n_faixas(k);
    if (n > NV_FAIXA_MAX) n = NV_FAIXA_MAX;
    for (int i = 0; i < n; i++) {
      char idioma[8] = "", nome[128] = "";
      VideoFaixa *f = &dst[i];
      memset(f, 0, sizeof *f);
      nvios_faixa(k, i, idioma, sizeof idioma, nome, sizeof nome);
      snprintf(f->idioma, sizeof f->idioma, "%s", idioma);
      snprintf(f->nome, sizeof f->nome, "%s", nome);
      if (nome[0]) snprintf(f->rotulo, sizeof f->rotulo, "%s", nome);
      else snprintf(f->rotulo, sizeof f->rotulo, "%s %d", k ? "Legenda" : "Faixa", i + 1);
      f->numero = i;
      f->ordinalMkv = -1;
      f->stream_index = -1;
      f->stream_id = -1;
    }
    if (k) iosNLeg = n; else iosNAudio = n;
  }
}

int video_iniciar(void) { return 1; }
int video_iniciar_auto(void) { return 1; }
int video_registro_negado(void) { return 0; }
int video_luna(const char *uri, const char *carga, void (*cb)(const char *, void *), void *ctx) {
  (void)uri; (void)carga; (void)cb; (void)ctx; return 0;
}

int video_gl_preparar(void) { return iosAtivo ? nvios_gl_preparar() : 0; }
unsigned video_gl_tex(void) { return iosAtivo ? nvios_gl_tex() : 0u; }

int video_tocar(const char *u) {
  snprintf(urlAtual, sizeof urlAtual, "%s", u ? u : "");
  if (!u || !*u) return 0;
  iosZerar();
  iosAtivo = 1; iosIniciando = 1;
  if (!nvios_abrir(u, iosCabs)) {
    NvIosEstado e;
    nvios_estado(&e);
    snprintf(iosErro, sizeof iosErro, "%s", e.erro[0] ? e.erro : "Could not open the source");
    iosIniciando = 0; iosFalhou = 1;
    return 0;
  }
  if (iosVel != VEL_NORMAL) nvios_velocidade((double)iosVel / 100.0);
  return 1;
}

// UMA VEZ POR QUADRO: le o AVPlayer e traduz para os flags que o app consulta.
void video_bombear(void) {
  if (!iosAtivo) return;
  nvios_estado(&iosSt);
  switch (iosSt.estado) {
    case NVIOS_PRONTO:
      if (!iosPronto) { iosPronto = 1; iosLerFaixas(); }
      iosIniciando = 0;
      break;
    case NVIOS_TERMINOU:
      iosIniciando = 0;
      iosTerminou = 1;
      break;
    case NVIOS_FALHOU:
      iosIniciando = 0;
      if (!iosFalhou) snprintf(iosErro, sizeof iosErro, "%s", iosSt.erro);
      iosFalhou = 1;
      break;
    default:
      break;
  }
  if (iosSt.bufferando && !iosBuf) iosBufDesde = SDL_GetTicks();
  iosBuf = iosSt.bufferando;
}

void video_parar(void) {
  nvios_parar();
  iosZerar();
}
void video_pausar(int p) {
  iosPausado = p ? 1 : 0;
  nvios_pausar(iosPausado);
}
int  video_pausa_confirmada(void) { return iosPausado; }
void video_volume(int pct) { nvios_volume(pct); }
void video_buscar(double s) {
  iosTerminou = 0;
  nvios_buscar(s);
}

// O quadro vai para a textura GL e o app o desenha no furo (gfx_furo*): nao ha
// plano de hardware para posicionar, e o AVFoundation nao recorta a fonte.
void video_janela(int x, int y, int w, int h) { (void)x; (void)y; (void)w; (void)h; }
void video_janela_fonte(int sx, int sy, int sw, int sh, int dx, int dy, int dw, int dh) {
  (void)sx; (void)sy; (void)sw; (void)sh; (void)dx; (void)dy; (void)dw; (void)dh;
}
void video_recorte_reaplicar(void) {}
void video_escala_definir(int sw, int sh) { (void)sw; (void)sh; }
int  video_recorte_fonte(void) { return 0; }   // so encaixa e estica

double video_pos(void) { return iosAtivo ? iosSt.pos : SIM.pos; }
double video_duracao(void) { return iosAtivo ? iosSt.dur : SIM.duracao; }
double video_creditos(void) { return 0.0; }
double video_buffer_fim(void) { return iosAtivo ? iosSt.bufferFim : SIM.bufferFim; }

static VideoStats simStats;
static int simStatsDef;
void video_simular_estatisticas(const VideoStats *s) {
  if (s) { simStats = *s; simStatsDef = 1; } else simStatsDef = 0;
}
void video_estatisticas(VideoStats *s) {
  if (simStatsDef) { *s = simStats; return; }
  video_stats_vazio(s);
  if (iosAtivo && iosSt.bufferFim > iosSt.pos) s->bufferSeg = iosSt.bufferFim - iosSt.pos;
}
void video_definir_dv(int dv) { (void)dv; }

int  video_tocando(void) { return iosPronto && !iosTerminou && !iosPausado; }
int  video_iniciando(void) { return iosIniciando; }
int  video_pronto(void) { return iosPronto; }

static int simDvTela = -1, simDvRecusas;
void video_dv_fase(VideoDvFase *f) { if (f) *f = SIM.dvFase; }
int  video_dv_candidato(const char *url) { (void)url; return SIM.dvCandidato; }
void video_dv_tela(int cobrindo) { simDvTela = cobrindo ? 1 : 0; }
void video_dv_recusar(void) { simDvRecusas++; SIM.dvFase.recusa = VIDEO_DV_NAO_PESSOA; }
void video_dv_segurar(int segurar) { (void)segurar; }
int  video_simulado_dv_tela(void) { return simDvTela; }
int  video_simulado_dv_recusas(void) { return simDvRecusas; }

int  video_ativo(void) { return iosAtivo; }
int  video_falhou(void) { return iosFalhou; }
const char *video_erro_texto(void) { return iosErro; }
int  video_decoder_anunciou(void) { return iosPronto || iosSt.larg > 0; }
int  video_audio_nao_suportado(void) { return 0; }
int  video_seek_desistiu(void) { return 0; }
int  video_terminou(void) { return iosTerminou; }
int  video_conflito_recurso(void) { return 0; }
unsigned video_bufferando_ms(void) { return iosBuf ? (SDL_GetTicks() - iosBufDesde) : 0u; }

int  video_n_audio(void) { return iosNAudio; }
int  video_n_legenda(void) { return iosNLeg; }
const VideoFaixa *video_audio(int i) { return i >= 0 && i < iosNAudio ? &iosAudios[i] : 0; }
const VideoFaixa *video_legenda(int i) { return i >= 0 && i < iosNLeg ? &iosLegs[i] : 0; }
int  video_legenda_ordinal_mkv(int i) { (void)i; return -1; }
int  video_mkv_sondado(void) { return 2; }
void video_sondar_mkv_agora(void) {}
int  video_audio_atual(void) { return iosNAudio ? nvios_faixa_atual(0) : 0; }
int  video_legenda_atual(void) { return iosNLeg ? nvios_faixa_atual(1) : -1; }
void video_escolher_audio(int i) { if (i >= 0 && i < iosNAudio) nvios_escolher_faixa(0, i); }
void video_escolher_legenda(int i) {
  if (i < 0) nvios_escolher_faixa(1, -1);
  else if (i < iosNLeg) nvios_escolher_faixa(1, i);
}
// Texto da legenda embutida, para o overlay do proprio app.
int  video_legenda_nativa(char *d, int t) { return iosAtivo ? nvios_legenda_texto(d, t) : 0; }
void video_legenda_externa(const char *u) { (void)u; }   // nao suportado neste backend
void video_legenda_estilo(const VideoLegendaEstilo *e) { (void)e; }

void video_definir_mp4(int m) { (void)m; }
void video_definir_reconexao(int sim) { (void)sim; }
int  video_recarregar(void) { return 0; }
int  video_reconectando(void) { return 0; }
void video_definir_cabecalhos(const char *cabs) { snprintf(iosCabs, sizeof iosCabs, "%s", cabs ? cabs : ""); }
const char *video_cabecalhos(void) { return iosCabs; }

int  video_tem_atmos(void) { return 0; }
int  video_tem_dolby_vision(void) { return 0; }
const char *video_hdr(void) { return "none"; }
int  video_largura(void) { return iosAtivo ? iosSt.larg : SIM.largura; }
int  video_altura(void) { return iosAtivo ? iosSt.alt : SIM.altura; }
int  video_pode_forcar_sdr(void) { return 0; }
void video_forcar_sdr(void) {}
void video_encerrar(void) { nvios_encerrar(); iosZerar(); }

int  video_velocidade_suportada(void) { return 1; }
void video_velocidade(int c) {
  iosVel = c > 0 ? c : VEL_NORMAL;
  nvios_velocidade((double)iosVel / 100.0);
}
int  video_velocidade_atual(void) { return iosVel; }
void video_velocidade_recusada(void) { video_velocidade(VEL_NORMAL); }
int  video_velocidade_bloqueada(void) { return 0; }
