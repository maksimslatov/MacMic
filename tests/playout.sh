#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./build-echo.sh
clang -O3 -Wall -fobjc-arc -Ivendor/rnnoise/include -c tests/clock.m -o .build/clock.obj
swiftc -O -import-objc-header tests/clock.h tests/ClockTest.swift Playout.swift .build/clock.obj .build/librnnoise.a .build/Echo.obj .build/libmacmic-apm.a -lc++ -framework Foundation -framework CoreAudio -o .build/playout-test
.build/playout-test
