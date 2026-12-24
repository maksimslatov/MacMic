#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./build-echo.sh
clang -O3 -Wall -fobjc-arc -Ivendor/rnnoise/include tests/audio.m .build/librnnoise.a .build/Echo.obj .build/libmacmic-apm.a -lc++ -framework Foundation -framework CoreAudio -o .build/audio-test
say -o .build/test.aiff 'This is a microphone test. One, two, three. Welcome to your new microphone.'
ffmpeg -loglevel error -i .build/test.aiff -f s16le -ac 1 -ar 48000 - | .build/audio-test
