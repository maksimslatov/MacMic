#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p bin .build vendor
./build-echo.sh
if [[ ! -d vendor/rnnoise ]]; then
  git clone https://github.com/xiph/rnnoise.git vendor/rnnoise
  git -C vendor/rnnoise checkout 70f1d256acd4b34a572f999a05c87bf00b67730d
fi
if [[ ! -f vendor/rnnoise/src/rnnoise_data.c ]]; then
  (cd vendor/rnnoise
   hash=$(cat model_version)
   file=rnnoise_data-$hash.tar.gz
   curl -fsSL "https://media.xiph.org/rnnoise/models/$file" -o "$file"
   echo "$hash  $file" | shasum -a 256 -c -
   tar xzf "$file")
fi
if [[ ! -f .build/librnnoise.a ]]; then
  (cd .build
   src=../vendor/rnnoise
   clang -O3 -I"$src"/include -I"$src"/src -c "$src"/src/{denoise,rnn,pitch,kiss_fft,celt_lpc,nnet,nnet_default,parse_lpcnet_weights,rnnoise_data,rnnoise_tables}.c
   ar rcs librnnoise.a *.o)
fi
clang -O3 -Wall -fobjc-arc -Ivendor/rnnoise/include -c Audio.m -o .build/Audio.obj
cp Receiver.swift .build/main.swift
swiftc -O -import-objc-header Audio.h .build/main.swift Playout.swift .build/Audio.obj .build/librnnoise.a .build/Echo.obj .build/libmacmic-apm.a -lc++ -framework AudioToolbox -framework CoreAudio -framework Foundation -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker MacMic.plist -o .build/macmic-new
codesign --force --sign - --identifier local.macmic.receiver .build/macmic-new
mv -f .build/macmic-new bin/macmic
