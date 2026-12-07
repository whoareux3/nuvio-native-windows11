// Ponte C <-> Objective-C do player do iOS (AVPlayer). Implementada em
// video_ios.m; usada por src/video_ios.inc, que traduz isto para o contrato
// video_*() de src/video.h.
//
// TUDO AQUI RODA NO FIO PRINCIPAL, o mesmo do laco de quadro (o SDL do iOS
// chama o main() dentro do runloop). Nao ha trava: AVPlayer, o contexto EAGL e
// a textura so podem ser tocados dali.
#ifndef NV_VIDEO_IOS_H
#define NV_VIDEO_IOS_H

#include <stddef.h>

enum {
  NVIOS_PARADO   = 0,   // nada aberto
  NVIOS_ABRINDO  = 1,   // pedido feito, ainda sem ReadyToPlay
  NVIOS_PRONTO   = 2,   // tocando ou pausado, com fonte valida
  NVIOS_TERMINOU = 3,   // chegou ao fim
  NVIOS_FALHOU   = -1
};

typedef struct {
  int    estado;        // NVIOS_*
  int    pausado;       // pausa pedida pelo app
  int    bufferando;    // esperando dados com a reproducao pedida
  int    larg, alt;     // tamanho do quadro em pixels; 0 = ainda nao sabe
  double pos, dur;      // segundos; dur 0 = desconhecida (ao vivo / ainda sem metadado)
  double bufferFim;     // posicao ate onde ha dados, em segundos
  char   erro[160];     // texto para a pessoa quando estado == NVIOS_FALHOU
} NvIosEstado;

// Abre `url` (http, https ou file) e comeca a tocar. `cabecalhos`: linhas
// "Nome: valor" separadas por \r\n ou \n; "" ou NULL = nenhum. 1 se aceitou o pedido
// (o resultado real chega por nvios_estado).
int  nvios_abrir(const char *url, const char *cabecalhos);
void nvios_parar(void);          // fecha a fonte; o player fica pronto para outra
void nvios_encerrar(void);       // fecha tudo, inclusive o cache de texturas
void nvios_pausar(int pausado);
void nvios_buscar(double segundos);
void nvios_volume(int pct);      // 0..100
void nvios_velocidade(double taxa);
void nvios_estado(NvIosEstado *e);

// Faixas de audio (legenda = 0) e de legenda (legenda = 1), a partir dos grupos
// de selecao de midia do arquivo. Valem depois de NVIOS_PRONTO.
int  nvios_n_faixas(int legenda);
// Preenche idioma ("en") e nome de exibicao. 1 se `i` existe.
int  nvios_faixa(int legenda, int i, char *idioma, size_t tamIdioma, char *nome, size_t tamNome);
int  nvios_faixa_atual(int legenda);              // indice, ou -1 (legenda desligada)
void nvios_escolher_faixa(int legenda, int i);    // i < 0 desliga a legenda
// Texto da legenda em vigor agora; 1 e preenche `dst` se ha fala na tela.
int  nvios_legenda_texto(char *dst, int tam);

// Textura GL do quadro atual. nvios_gl_preparar precisa do contexto GL corrente
// (o app a chama uma vez por quadro, antes de desenhar); devolve 1 se mexeu no
// estado do GL (o chamador restaura). nvios_gl_tex devolve 0 sem quadro.
int      nvios_gl_preparar(void);
unsigned nvios_gl_tex(void);

#endif
