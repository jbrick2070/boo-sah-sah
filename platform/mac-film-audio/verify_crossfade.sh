#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
bin="$(mktemp -t boo-crossfade.XXXXXX)"
trap 'rm -f "$bin"' EXIT HUP INT TERM
xcrun clang++ -std=c++20 -O2 -Iinclude platform/mac-film-audio/verify_crossfade.cpp src/audio/engine.cpp -o "$bin"
"$bin"
