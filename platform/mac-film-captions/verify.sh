#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-captions.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
xcrun clang++ -std=c++20 -O2 -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Iplatform/mac-film-captions \
 platform/mac-film-captions/FilmCaptions.cpp platform/mac-film-captions/verify.cpp "$build/cues.cpp" "$build/support.cpp" src/core/json.cpp -Wl,-dead_strip -o "$build/verify"
"$build/verify"
python3 platform/mac-film-captions/check-player.py
