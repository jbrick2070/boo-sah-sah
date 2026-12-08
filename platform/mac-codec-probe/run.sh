#!/bin/sh
set -eu
cd "$(dirname "$0")"
bin="$(mktemp -t boo-codec-probe.XXXXXX)"
trap 'rm -f "$bin"' EXIT HUP INT TERM
xcrun clang++ -std=c++17 -fobjc-arc -framework Foundation -framework CoreMedia -framework CoreVideo -framework VideoToolbox codec_probe.mm -o "$bin"
"$bin" "$@"
