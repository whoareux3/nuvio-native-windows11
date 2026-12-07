#!/usr/bin/env bash
# Builds the iOS app (arm64, device) and packs an UNSIGNED Nuvio.ipa.
#
# Needs macOS + Xcode command line tools + cmake + python3 (a GitHub Actions
# macos runner has all of it). It does NOT run on Linux: the iOS SDK only exists
# on a Mac. The IPA is meant to be signed on the phone's side by a sideloader
# (AltStore / SideStore / Sideloadly), which re-signs it with the user's Apple ID.
#
# Usage:  bash ios/build-ios.sh            (from anywhere)
# Env:    IOS_MIN=15.0        minimum iOS version
#         VERIFY_TLS=1        embed art/cacert.pem so curl verifies certificates
#                             (default: off, same as upstream; see README-IOS.md)
#         SKIP_DEPS=1         reuse ios/build/prefix (CI cache hit)
#         NUVIO_SUPABASE_URL, NUVIO_SUPABASE_ANON_KEY, ... see ios/gen_config.py
# Output: ios/build/Nuvio.ipa
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

MINOS="${IOS_MIN:-15.0}"
SDL_V=2.30.8
IMG_V=2.8.2
TTF_V=2.22.0
SSL_V=3.0.15
CURL_V=8.10.1
CURL_TAG="curl-${CURL_V//./_}"

B="$ROOT/ios/build"
SRCS="$B/src"            # extracted dependency sources
PREFIX="$B/prefix"       # installed static libs + headers
OBJ="$B/obj"
LOG="$B/log"
STAGE="$B/stage"
APP="$STAGE/Payload/Nuvio.app"
mkdir -p "$SRCS" "$PREFIX" "$OBJ" "$LOG" "$STAGE"

die() { echo "ERROR: $*" >&2; exit 1; }
[ "$(uname -s)" = "Darwin" ] || die "this script needs macOS (iOS SDK); use the GitHub Actions workflow"
command -v xcrun  >/dev/null || die "xcrun not found (install Xcode command line tools)"
command -v cmake  >/dev/null || die "cmake not found (brew install cmake)"
command -v python3 >/dev/null || die "python3 not found"

case "$ROOT" in *" "*) die "checkout path must not contain spaces: $ROOT" ;; esac
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
CC=(xcrun --sdk iphoneos clang)
JOBS="$(sysctl -n hw.ncpu)"
TARGET_FLAGS=(-arch arm64 -isysroot "$SDK" -miphoneos-version-min="$MINOS")
echo "== SDK: $SDK  min iOS: $MINOS  jobs: $JOBS"

# Runs a command, keeping its output in a log; shows the tail only on failure.
step() {
  local nome="$1"; shift
  echo "== $nome"
  if ! "$@" >"$LOG/$nome.log" 2>&1; then
    echo "---- $nome FAILED, last 60 log lines ($LOG/$nome.log):" >&2
    tail -n 60 "$LOG/$nome.log" >&2
    exit 1
  fi
}

# NOTE on the helpers below: `step` runs them inside an `if`, where bash ignores
# `set -e`, so every command is chained with && (a failure in the middle must
# fail the whole helper, not just be skipped).
fetch() {  # fetch <url> <dir-name>  -> extracts into $SRCS/<dir-name>
  local url="$1" dir="$2"
  [ -d "$SRCS/$dir" ] && return 0
  curl -fL --retry 4 --retry-delay 3 -sS -o "$SRCS/$dir.tgz" "$url" \
    && tar -xzf "$SRCS/$dir.tgz" -C "$SRCS" \
    && [ -d "$SRCS/$dir" ]
}

CM_COMMON=(
  -G "Unix Makefiles"
  -DCMAKE_SYSTEM_NAME=iOS
  -DCMAKE_OSX_SYSROOT=iphoneos
  -DCMAKE_OSX_ARCHITECTURES=arm64
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MINOS"
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_INSTALL_PREFIX="$PREFIX"
  -DCMAKE_PREFIX_PATH="$PREFIX"
  -DCMAKE_FIND_ROOT_PATH="$PREFIX"
  -DBUILD_SHARED_LIBS=OFF
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON
  # try_compile would link a test executable, which needs code signing on iOS.
  -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
)

cmake_dep() {  # cmake_dep <name> <srcdir> [extra cmake args...]
  local nome="$1" src="$2"; shift 2
  cmake -S "$src" -B "$B/cm-$nome" "${CM_COMMON[@]}" "$@" \
    && cmake --build "$B/cm-$nome" --config Release -j "$JOBS" \
    && cmake --install "$B/cm-$nome" --config Release
}

# ------------------------------------------------------------------ dependencies
if [ -z "${SKIP_DEPS:-}" ] || [ ! -f "$PREFIX/lib/libSDL2.a" ]; then

  if [ ! -f "$PREFIX/lib/libSDL2.a" ]; then
    step fetch-sdl fetch "https://github.com/libsdl-org/SDL/releases/download/release-$SDL_V/SDL2-$SDL_V.tar.gz" "SDL2-$SDL_V"
    step build-sdl cmake_dep sdl "$SRCS/SDL2-$SDL_V" -DSDL_SHARED=OFF -DSDL_STATIC=ON -DSDL_TEST=OFF
  fi

  if [ ! -f "$PREFIX/lib/libSDL2_image.a" ]; then
    step fetch-image fetch "https://github.com/libsdl-org/SDL_image/releases/download/release-$IMG_V/SDL2_image-$IMG_V.tar.gz" "SDL2_image-$IMG_V"
    # Decoding goes through ImageIO (Apple) + the bundled stb; no external codecs.
    step build-image cmake_dep image "$SRCS/SDL2_image-$IMG_V" \
      -DSDL2_DIR="$PREFIX/lib/cmake/SDL2" \
      -DSDL2IMAGE_SAMPLES=OFF -DSDL2IMAGE_VENDORED=OFF -DSDL2IMAGE_DEPS_SHARED=OFF \
      -DSDL2IMAGE_BACKEND_IMAGEIO=ON -DSDL2IMAGE_BACKEND_STB=ON \
      -DSDL2IMAGE_AVIF=OFF -DSDL2IMAGE_JXL=OFF -DSDL2IMAGE_TIF=OFF -DSDL2IMAGE_WEBP=OFF \
      -DSDL2IMAGE_PNG=OFF -DSDL2IMAGE_JPG=OFF
  fi

  if [ ! -f "$PREFIX/lib/libSDL2_ttf.a" ]; then
    step fetch-ttf fetch "https://github.com/libsdl-org/SDL_ttf/releases/download/release-$TTF_V/SDL2_ttf-$TTF_V.tar.gz" "SDL2_ttf-$TTF_V"
    step build-ttf cmake_dep ttf "$SRCS/SDL2_ttf-$TTF_V" \
      -DSDL2_DIR="$PREFIX/lib/cmake/SDL2" \
      -DSDL2TTF_SAMPLES=OFF -DSDL2TTF_VENDORED=ON -DSDL2TTF_HARFBUZZ=OFF \
      -DFT_DISABLE_BROTLI=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_PNG=ON -DFT_DISABLE_HARFBUZZ=ON
    # The vendored FreeType may or may not be installed next to SDL2_ttf.
    if [ ! -f "$PREFIX/lib/libfreetype.a" ]; then
      f="$(find "$B/cm-ttf" -name 'libfreetype*.a' | head -n 1)"
      if [ -n "$f" ]; then cp "$f" "$PREFIX/lib/libfreetype.a"; fi
    fi
  fi

  if [ ! -f "$PREFIX/lib/libcrypto.a" ]; then
    step fetch-openssl fetch "https://github.com/openssl/openssl/releases/download/openssl-$SSL_V/openssl-$SSL_V.tar.gz" "openssl-$SSL_V"
    build_openssl() {
      ( cd "$SRCS/openssl-$SSL_V" \
        && ./Configure ios64-xcrun no-shared no-tests no-apps no-dso no-async \
             -mios-version-min="$MINOS" --prefix="$PREFIX" --openssldir="$PREFIX/ssl" \
        && make -j "$JOBS" build_libs \
        && make install_dev )
    }
    step build-openssl build_openssl
  fi

  if [ ! -f "$PREFIX/lib/libcurl.a" ]; then
    step fetch-curl fetch "https://github.com/curl/curl/releases/download/$CURL_TAG/curl-$CURL_V.tar.gz" "curl-$CURL_V"
    # The cmake find modules only look inside the iOS sysroot, so OpenSSL is
    # given by absolute path.
    step build-curl cmake_dep curl "$SRCS/curl-$CURL_V" \
      -DBUILD_CURL_EXE=OFF -DBUILD_TESTING=OFF -DBUILD_LIBCURL_DOCS=OFF -DBUILD_MISC_DOCS=OFF \
      -DENABLE_CURL_MANUAL=OFF \
      -DCURL_USE_OPENSSL=ON -DOPENSSL_ROOT_DIR="$PREFIX" \
      -DOPENSSL_INCLUDE_DIR="$PREFIX/include" \
      -DOPENSSL_SSL_LIBRARY="$PREFIX/lib/libssl.a" \
      -DOPENSSL_CRYPTO_LIBRARY="$PREFIX/lib/libcrypto.a" \
      -DCURL_USE_LIBPSL=OFF -DCURL_USE_LIBSSH2=OFF -DCURL_USE_LIBSSH=OFF \
      -DUSE_NGHTTP2=OFF -DUSE_LIBIDN2=OFF -DCURL_BROTLI=OFF -DCURL_ZSTD=OFF \
      -DCURL_DISABLE_LDAP=ON -DCURL_DISABLE_LDAPS=ON \
      -DCURL_CA_BUNDLE=none -DCURL_CA_PATH=none
  fi
fi

for f in libSDL2.a libSDL2_image.a libSDL2_ttf.a libssl.a libcrypto.a libcurl.a; do
  [ -f "$PREFIX/lib/$f" ] || die "missing $PREFIX/lib/$f (see $LOG)"
done

# ----------------------------------------------------------------------- config
VERSION="$(python3 -I ios/gen_config.py "$ROOT" "$B/nv_config.h")"
echo "== version $VERSION"

# ---------------------------------------------------------------------- compile
CFLAGS=(
  "${TARGET_FLAGS[@]}"
  -std=gnu11 -O2 -g0 -pipe -fvisibility=default
  -w                                   # upstream is not warning-clean on every target
  -DNV_IOS -DNV_TOUCH_UI -DNV_GLES_NO_MAC -DNV_LINUX_DESKTOP
  -Isrc -Iios -I"$PREFIX/include" -I"$PREFIX/include/SDL2"
  -include "$ROOT/ios/nv_ios_compat.h"   # system() is prohibited by the iOS SDK
  -include "$B/nv_config.h"
)
SRC_C=( src/*.c src/dts/*.c ios/rede_ios.c ios/ios_main.c ios/video_ios.m )
echo "== compiling ${#SRC_C[@]} files"
rm -rf "$OBJ"; mkdir -p "$OBJ"
export NV_CC="${CC[*]}" NV_CFLAGS="${CFLAGS[*]}" NV_OBJ="$OBJ"
printf '%s\n' "${SRC_C[@]}" | xargs -P "$JOBS" -n 1 bash ios/cc1.sh

if [ -f "$OBJ/fails.txt" ]; then
  echo "---- compile failures ($(wc -l < "$OBJ/fails.txt") files), first errors of each:" >&2
  while read -r f; do
    echo "## $f" >&2
    grep -h "error" "$OBJ/$(echo "$f" | tr '/' '_').err" | head -n 12 >&2 || true
  done < "$OBJ/fails.txt"
  exit 1
fi

# ------------------------------------------------------------------------- link
echo "== linking"
mkdir -p "$APP"
FW=()
for fw in UIKit Foundation OpenGLES QuartzCore CoreGraphics CoreMotion CoreVideo CoreMedia \
          AVFoundation AudioToolbox CoreAudio CoreHaptics GameController CoreBluetooth Metal \
          ImageIO MobileCoreServices Security SystemConfiguration CoreFoundation; do
  FW+=(-framework "$fw")
done
EXTRA=()
[ -f "$PREFIX/lib/libfreetype.a" ] && EXTRA+=(-lfreetype)
"${CC[@]}" "${TARGET_FLAGS[@]}" -o "$APP/Nuvio" "$OBJ"/*.o \
  -L"$PREFIX/lib" -lSDL2_image -lSDL2_ttf ${EXTRA[@]+"${EXTRA[@]}"} -lSDL2 -lcurl -lssl -lcrypto \
  -lz -lc++ -lm -ObjC -Wl,-dead_strip "${FW[@]}" >"$LOG/link.log" 2>&1 \
  || { echo "---- link FAILED:" >&2; grep -E "error|undefined|Undefined|symbol" "$LOG/link.log" | head -n 40 >&2; exit 1; }

# ----------------------------------------------------------------------- bundle
echo "== bundle"
sed -e "s/@VERSION@/$VERSION/g" -e "s/@MINOS@/$MINOS/g" ios/Info.plist.in > "$APP/Info.plist"
plutil -lint "$APP/Info.plist" >/dev/null
printf 'APPL????' > "$APP/PkgInfo"

for d in art fonts licencas; do
  [ -d "deploy/app/$d" ] && cp -R "deploy/app/$d" "$APP/$d"
done
if [ -n "${VERIFY_TLS:-}" ]; then
  curl -fL --retry 4 -sS -o "$APP/art/cacert.pem" https://curl.se/ca/cacert.pem
  grep -q "BEGIN CERTIFICATE" "$APP/art/cacert.pem" || die "cacert.pem download looks wrong"
  echo "== TLS verification ON (art/cacert.pem bundled)"
else
  echo "== TLS verification OFF (upstream behaviour)"
fi

ICON=deploy/app/icon-large.png
for spec in "60x60@2x:120" "60x60@3x:180" "76x76:76" "76x76@2x:152" "83.5x83.5@2x:167"; do
  name="${spec%%:*}"; px="${spec##*:}"
  sips -z "$px" "$px" "$ICON" --out "$APP/AppIcon$name.png" >/dev/null
done
find "$APP" -name .DS_Store -delete

# ------------------------------------------------------------------------ sanity
echo "== checks"
lipo -info "$APP/Nuvio"
vtool -show-build "$APP/Nuvio" | grep -E "platform|minos" || true
vtool -show-build "$APP/Nuvio" | grep -q "platform IOS" || die "binary is not built for iOS"
# Everything non-system must be linked in statically: any other dylib would be
# missing on the phone.
BAD="$(otool -L "$APP/Nuvio" | tail -n +2 | awk '{print $1}' | grep -vE '^(/usr/lib/|/System/Library/)' || true)"
[ -z "$BAD" ] || die "unexpected dynamic dependencies: $BAD"

# --------------------------------------------------------------------------- ipa
rm -f "$B/Nuvio.ipa"
(cd "$STAGE" && zip -qry "$B/Nuvio.ipa" Payload)
echo "== done: $B/Nuvio.ipa ($(du -h "$B/Nuvio.ipa" | cut -f1))"
