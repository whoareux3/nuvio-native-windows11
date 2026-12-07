// Incluido a forca (-include) em todo arquivo C do build do iOS.
//
// O SDK do iOS marca system() como indisponivel: usa-lo e erro de compilacao,
// mesmo em ramos que nunca rodam aqui (lancar o navegador no webOS, instalar
// IPK, abrir URL no macOS). Esses ramos sao codigo morto no iOS; este macro os
// deixa compilar e devolver falha, em vez de espalhar #ifdef por arquivos que
// os outros alvos compartilham. Tem de vir DEPOIS de stdlib.h, que declara a
// funcao.
#ifndef NV_IOS_COMPAT_H
#define NV_IOS_COMPAT_H
#include <stdlib.h>
#undef system
#define system(cmd) ((void)(cmd), -1)
#endif
