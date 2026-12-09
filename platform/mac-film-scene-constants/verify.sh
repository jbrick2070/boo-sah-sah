#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-scene-constants.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
python3 platform/mac-film-scene-constants/extract-reference.py "$tmp/reference.cpp"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iplatform/mac-film-scene-constants -Iinclude -Isrc/render \
  platform/mac-film-scene-constants/FilmSceneConstants.cpp platform/mac-film-scene-constants/verify.cpp \
  "$tmp/reference.cpp" src/render/m1_scene.cpp src/render/city_modules.cpp src/audio/audio_reactive.cpp \
  -Wl,-dead_strip -o "$tmp/verify"
"$tmp/verify"
