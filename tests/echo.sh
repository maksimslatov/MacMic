#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./build-echo.sh
say -v Daniel -o .build/far.aiff 'Hello, can you hear me clearly? I am testing this speaker in a call with friends. The sun is out today.'
say -v Samantha -o .build/near.aiff 'We are both talking now. This is my own voice, speaking at the same time as the other side.'
for f in far near; do
  ffmpeg -y -loglevel error -i ".build/$f.aiff" -f f32le -ac 1 -ar 48000 ".build/$f.f32"
done
for test in echo overlap; do
  clang -O3 -Wall -fobjc-arc -Ivendor/rnnoise/include "tests/$test.m" .build/librnnoise.a .build/Echo.obj .build/libmacmic-apm.a -lc++ -framework Foundation -framework CoreAudio -o ".build/$test-test"
  ".build/$test-test"
done
