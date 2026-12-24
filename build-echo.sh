#!/bin/bash
# Build a self-contained AEC3 with the Abseil release pinned by WebRTC's wrap file.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p .build
src=.build/webrtc-audio-processing-1.3
if [[ ! -f .build/libmacmic-apm.a || ! -d "$src" ]]; then
  if [[ ! -d "$src" ]]; then
    curl -fLsS --retry 3 https://deb.debian.org/debian/pool/main/w/webrtc-audio-processing/webrtc-audio-processing_1.3.orig.tar.gz -o .build/webrtc.tar.gz
    echo '95552fc17faa0202133707bbb3727e8c2cf64d4266fe31bfdb2298d769c1db75  .build/webrtc.tar.gz' | shasum -a 256 -c -
    tar xzf .build/webrtc.tar.gz -C .build
  fi
  export PATH="$PWD/.build/aec-tools/bin:$PATH"
  if [[ ! -x .build/aec-tools/bin/meson || ! -x .build/aec-tools/bin/ninja ]]; then
    python3 -m venv .build/aec-tools
    python -m pip install meson==1.12.1 ninja==1.13.2
  fi
  meson setup .build/apm "$src" --buildtype=release --default-library=static --wrap-mode=forcefallback
  ninja -C .build/apm -j6
  find .build/apm -type f -name '*.a' -print > .build/apm-libs
  xcrun libtool -static -no_warning_for_no_symbols -filelist .build/apm-libs -o .build/libmacmic-apm.a
fi
arch=()
if [[ $(uname -m) == arm64 ]]; then arch=(-DWEBRTC_ARCH_ARM64 -DWEBRTC_HAS_NEON); fi
clang++ "${arch[@]}" -DWEBRTC_APM_DEBUG_DUMP=0 -std=c++17 -O3 -DNDEBUG -DWEBRTC_POSIX -DWEBRTC_MAC -DWEBRTC_LIBRARY_IMPL \
    -isystem "$src/webrtc" -isystem "$src/subprojects/abseil-cpp-20230125.1" \
    -Wall -c Echo.cpp -o .build/Echo.obj
