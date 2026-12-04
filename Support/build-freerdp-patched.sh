#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/.build"
SOURCE_DIR="$BUILD_DIR/FreeRDP-3.34.0"
SOURCE_ARCHIVE="$BUILD_DIR/FreeRDP-3.34.0.tar.gz"
PATCH_FILE="$PROJECT_DIR/Support/patches/freerdp-3.34.0-verify-zero-file-size.patch"
LOCAL_FILES_PATCH_FILE="$PROJECT_DIR/Support/patches/freerdp-3.34.0-macos-local-file-clipboard.patch"
METAL_RESIZE_PATCH_FILE="$PROJECT_DIR/Support/patches/freerdp-3.34.0-macos-metal-resize.patch"
CMAKE_VERSION="4.5.1"
CMAKE_ARCHIVE="$BUILD_DIR/cmake-$CMAKE_VERSION-macos-universal.tar.gz"
CMAKE_SHA256="e1fb288543e4eb2a410e385ecebc64323bda51f0205782f2b094ccd5d572ca2d"
FREERDP_SHA256="a7a26f1d208a2239f010ba19b44538d872205973b9eed591c69b5573cd9f6b48"

mkdir -p "$BUILD_DIR"

CMAKE_BIN=""
if command -v cmake >/dev/null 2>&1; then
  CMAKE_BIN="$(command -v cmake)"
elif [[ -x "$BUILD_DIR/toolchain/CMake.app/Contents/bin/cmake" ]]; then
  CMAKE_BIN="$BUILD_DIR/toolchain/CMake.app/Contents/bin/cmake"
else
  curl -fL --retry 2 -o "$CMAKE_ARCHIVE" \
    "https://github.com/Kitware/CMake/releases/download/v$CMAKE_VERSION/cmake-$CMAKE_VERSION-macos-universal.tar.gz"
  actual="$(shasum -a 256 "$CMAKE_ARCHIVE" | awk '{print $1}')"
  [[ "$actual" == "$CMAKE_SHA256" ]] || { echo "CMake archive checksum mismatch" >&2; exit 1; }
  mkdir -p "$BUILD_DIR/toolchain"
  tar -xzf "$CMAKE_ARCHIVE" -C "$BUILD_DIR/toolchain" --strip-components=1
  CMAKE_BIN="$BUILD_DIR/toolchain/CMake.app/Contents/bin/cmake"
fi

if [[ ! -f "$SOURCE_ARCHIVE" ]] || [[ "$(shasum -a 256 "$SOURCE_ARCHIVE" | awk '{print $1}')" != "$FREERDP_SHA256" ]]; then
  curl -fL --retry 2 -o "$SOURCE_ARCHIVE" \
    https://github.com/FreeRDP/FreeRDP/archive/refs/tags/3.34.0.tar.gz
  actual="$(shasum -a 256 "$SOURCE_ARCHIVE" | awk '{print $1}')"
  [[ "$actual" == "$FREERDP_SHA256" ]] || { echo "FreeRDP archive checksum mismatch" >&2; exit 1; }
fi

rm -rf "$SOURCE_DIR"
mkdir -p "$SOURCE_DIR"
tar -xzf "$SOURCE_ARCHIVE" -C "$SOURCE_DIR" --strip-components=1
patch -d "$SOURCE_DIR" -p1 < "$PATCH_FILE"
patch -d "$SOURCE_DIR" -p1 < "$LOCAL_FILES_PATCH_FILE"
patch -d "$SOURCE_DIR" -p1 < "$METAL_RESIZE_PATCH_FILE"

"$CMAKE_BIN" -S "$SOURCE_DIR" -B "$BUILD_DIR/freerdp-build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
  -DCMAKE_INSTALL_PREFIX="$BUILD_DIR/freerdp-install" \
  -DCMAKE_INSTALL_NAME_DIR='@rpath' \
  -DBUILD_SHARED_LIBS=ON \
  -DBUILD_TESTING=OFF \
  -DCMAKE_PREFIX_PATH=/opt/homebrew \
  -DWITH_X11=ON \
  -DWITH_JPEG=ON \
  -DWITH_MANPAGES=OFF \
  -DWITH_WEBVIEW=OFF \
  -DWITH_CLIENT_SDL=ON \
  -DWITH_CLIENT_SDL2=OFF \
  -DWITH_CLIENT_SDL3=ON \
  -DCHANNEL_RDPEWA=ON \
  -DWITH_CLIPRDR_FILE_APPLE=ON \
  -DWITH_FUSE=OFF

"$CMAKE_BIN" --build "$BUILD_DIR/freerdp-build" --target sdl3-freerdp --parallel 4
