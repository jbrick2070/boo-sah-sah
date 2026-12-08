#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-ibl.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -std=metal4.0 -c platform/mac-film-path-split/FilmPathIrradiance.metal -o "$build/path.air"
xcrun metallib "$build/path.air" -o "$build/path.metallib"
xcrun metal -c platform/mac-film-orbital/orbital.metal -o "$build/other.air"
xcrun metallib "$build/other.air" -o "$build/other.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-path-split/verify.mm platform/mac-film-path-split/FilmPathIrradiance.mm src/render/bmesh.cpp src/render/btex.cpp \
    src/render/m1_scene.cpp src/render/city_modules.cpp -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/verify"
"$build/verify" assets "$build/path.metallib" "$build/other.metallib"
