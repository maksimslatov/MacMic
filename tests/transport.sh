#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./build-echo.sh
clang -O3 -Wall -fobjc-arc -Ivendor/rnnoise/include tests/loopback.m .build/librnnoise.a .build/Echo.obj .build/libmacmic-apm.a -lc++ -framework Foundation -framework CoreAudio -o .build/loopback
.build/testenv/bin/python tests/transport.py "$@"
