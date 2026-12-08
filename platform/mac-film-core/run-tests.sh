#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

# Generate a Mac adaptation of the shared cue parser in a temporary directory.
# Only its Windows-specific SHA-256 routine is replaced; cue logic is unchanged.
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-core.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
xcrun clang++ -std=c++20 -O2 -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-core/tests.cpp "$build/cues.cpp" "$build/support.cpp" src/core/json.cpp \
    src/render/m1_scene.cpp src/render/city_modules.cpp platform/mac-taipei/audio_engine.cpp \
    -Wl,-dead_strip -o "$build/film-core-tests"
"$build/film-core-tests" assets/cues/film_360s.json
