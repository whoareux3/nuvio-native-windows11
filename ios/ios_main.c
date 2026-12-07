// Ponto de entrada do app no iOS.
//
// O SDL2 renomeia o main() do app para SDL_main (SDL_main.h, via SDL.h) e o
// iOS precisa que quem chama UIApplicationMain seja o SDL: SDL_UIKitRunApp
// monta o UIApplication, cria a janela e so entao chama o SDL_main. Este
// arquivo NAO inclui SDL.h de proposito, para o main abaixo continuar sendo o
// main de verdade.
extern int SDL_main(int argc, char *argv[]);
extern int SDL_UIKitRunApp(int argc, char *argv[], int (*mainFunction)(int, char *[]));

int main(int argc, char *argv[]) {
  return SDL_UIKitRunApp(argc, argv, SDL_main);
}
