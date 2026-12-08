#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-particles.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
xcrun metal -c platform/mac-film-particles/FilmParticles.metal -o "$build/particles.air"
xcrun metallib "$build/particles.air" -o "$build/particles.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Isrc/core \
    platform/mac-film-particles/verify.mm platform/mac-film-particles/FilmParticleRenderer.mm \
    "$build/cues.cpp" "$build/support.cpp" src/core/json.cpp src/render/m1_scene.cpp src/render/city_modules.cpp \
    -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/verify"
"$build/verify" assets "$build/particles.metallib"
