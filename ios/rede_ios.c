// Tabela nome -> funcao da libcurl LINKADA ESTATICAMENTE no app do iOS.
//
// O resto do app (src/rede.c) nunca inclui curl.h: carrega a libcurl com
// dlopen/dlsym e guarda ponteiros de funcao, o que permite trocar a lib por
// alvo. O iOS nao deixa abrir biblioteca solta, entao em vez de dlsym o rede.c
// chama nv_ios_curl_sym(), que devolve o endereco da funcao ja presente no
// binario. Este arquivo e o unico que ve curl.h.
#include <curl/curl.h>
#include <string.h>

void *nv_ios_curl_sym(const char *nome) {
  static const struct { const char *nome; void *fn; } tabela[] = {
    { "curl_easy_init",      (void *)curl_easy_init },
    { "curl_easy_setopt",    (void *)curl_easy_setopt },
    { "curl_easy_perform",   (void *)curl_easy_perform },
    { "curl_easy_cleanup",   (void *)curl_easy_cleanup },
    { "curl_easy_getinfo",   (void *)curl_easy_getinfo },
    { "curl_easy_reset",     (void *)curl_easy_reset },
    { "curl_easy_send",      (void *)curl_easy_send },
    { "curl_easy_recv",      (void *)curl_easy_recv },
    { "curl_global_init",    (void *)curl_global_init },
    { "curl_slist_append",   (void *)curl_slist_append },
    { "curl_slist_free_all", (void *)curl_slist_free_all },
    { "curl_getdate",        (void *)curl_getdate },
    { "curl_version_info",   (void *)curl_version_info },
  };
  if (!nome) return NULL;
  for (size_t i = 0; i < sizeof tabela / sizeof tabela[0]; i++)
    if (!strcmp(tabela[i].nome, nome)) return tabela[i].fn;
  return NULL;
}

// Verificacao de TLS OPCIONAL. O upstream desliga a verificacao (o pacote de CAs
// de aparelhos antigos nao conhece os hosts dos addons). A libcurl estatica do
// iOS nao tem pacote de CAs nenhum, entao so da para verificar se o app trouxer
// o seu: o workflow com verify_tls=true embute art/cacert.pem. Sem o arquivo,
// devolve NULL e o rede.c segue o comportamento do upstream.
#include <SDL.h>
#include <stdio.h>

const char *nv_ios_cacert(void) {
  static int feito;
  static char caminho[1024];
  if (!feito) {
    feito = 1;
    char *base = SDL_GetBasePath();
    if (base) {
      FILE *f;
      snprintf(caminho, sizeof caminho, "%sart/cacert.pem", base);
      SDL_free(base);
      f = fopen(caminho, "rb");
      if (f) fclose(f); else caminho[0] = 0;
    }
  }
  return caminho[0] ? caminho : NULL;
}
