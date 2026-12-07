# Nuvio native on iOS (unofficial port)

An iPhone/iPad build of this C/SDL2/GLES2 client. Video plays through Apple's
**AVPlayer**, drawn into the app's own GL scene (same "texture in the hole"
contract as the Windows libmpv build). The IPA is built on a GitHub Actions
macOS runner, **unsigned**, and you sign it on install with a sideloader.

## Get the IPA

1. Fork `nandanch19101-byte/nuvio-native-windows11` on GitHub.
2. Add the port to your fork (pick one):
   - Git: `git apply nuvio-ios-port.patch`, then commit and push.
   - No git: unzip `nuvio-ios-port-overlay.zip` over a clone of your fork (it only
     adds/replaces files), then commit and push. The `.github` folder is hidden on
     some systems; it must be included.
3. On your fork: **Actions -> "Build iOS IPA" -> Run workflow.** (If Actions are
   disabled on a fresh fork, click the green button to enable them first.)
4. Wait for the job (first run ~20-40 min, later runs are faster thanks to the
   dependency cache). Download the artifact **Nuvio-ios-unsigned-ipa** (a zip
   containing `Nuvio.ipa`).
5. Install `Nuvio.ipa` with AltStore, SideStore or Sideloadly. A free Apple ID
   signature lasts 7 days; the sideloader refreshes it.

If the job fails, download the `ios-build-logs` artifact (or read the red step)
and send me the first error. See "Not verified" below: a first failure is likely.

## Optional secrets (Settings -> Secrets and variables -> Actions)

Supabase URL/key already come from `win32/client_secrets.json`. You can override
them or add: `NUVIO_SUPABASE_URL`, `NUVIO_SUPABASE_ANON_KEY`, `TV_LOGIN_WEB_BASE_URL`,
`TRAKT_CLIENT_ID`, `TRAKT_CLIENT_SECRET`, `SIMKL_CLIENT_ID`, `TMDB_API_KEY`.
Without Trakt keys, Trakt login does not work.

## What works / what does not

- UI, catalog, addons, accounts: same code as the other targets, touch layout
  (`NV_TOUCH_UI`), portrait + landscape.
- **AVPlayer cannot open MKV, AVI or WebM.** It plays MP4/MOV/M4V and HLS, with
  H.264/HEVC video and AAC/AC3/E-AC3 audio. Most torrent/debrid sources are MKV, so
  expect many streams to fail with "format not supported". This is an Apple limit,
  not something the app can work around. The real fix is an mpv/VLC-based player or
  handing the URL to an external player (VLC, Infuse); neither is in this port.
- Embedded subtitles (mov_text, HLS WebVTT/CEA) work; external .srt/.vtt from addons
  are not loaded. No video crop/zoom modes, no Dolby Vision/HDR switching, no Luna.
- TLS: like upstream, certificate verification is **off** for the app's own HTTP
  requests (addon catalogs, login). Run the workflow with `verify_tls` ticked to
  bundle a CA list and verify; some addon hosts with odd certificates may then fail.
  The AVPlayer video connection always verifies (iOS does it).
- Sideload only. The project is GPL-licensed; the App Store is not an option.

## Not verified

Written and checked on Linux, not on a Mac: the whole C code base compiles and links
(minus Apple libs) with the iOS flag set, but `ios/video_ios.m` (AVPlayer,
CoreVideo texture cache), the SDL/OpenSSL/curl cross-builds in `ios/build-ios.sh`,
and everything at runtime have never run. Treat the first CI run as the first real
test.

## Files

- `ios/build-ios.sh` - builds deps + app, assembles `Nuvio.app`, zips the IPA.
- `ios/video_ios.m`, `ios/video_ios.h`, `src/video_ios.inc` - AVPlayer backend.
- `ios/rede_ios.c` - static libcurl symbol table (iOS forbids loose `dlopen`).
- `ios/ios_main.c`, `ios/nv_ios_compat.h`, `ios/Info.plist.in`, `ios/gen_config.py`, `ios/cc1.sh`.
- `.github/workflows/build-ios.yml` - the manual workflow.
- Small `NV_IOS` branches in `src/` (gl_compat.h, main.c, gfx.c, video.c, rede.c, ...).
