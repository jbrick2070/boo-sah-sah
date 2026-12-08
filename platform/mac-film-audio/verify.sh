#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin="$(mktemp -t boo-film-audio.XXXXXX)"
trap 'rm -f "$bin"' EXIT HUP INT TERM
xcrun clang++ -std=c++20 -O2 -fobjc-arc -DBOO_AUDIO_VERIFY -I../../include FilmAudio.mm verify.mm ../../src/audio/engine.cpp -framework Foundation -framework AVFoundation -framework AudioToolbox -framework CoreAudio -o "$bin"
"$bin" "${1:---offline}"
