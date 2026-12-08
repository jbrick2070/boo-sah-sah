#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
output=${1:-"${TMPDIR:-/tmp}/boo-city.png"}
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-gpu.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -c platform/mac-film-city/CityShaders.metal -o "$build/city.air"
xcrun metallib "$build/city.air" -o "$build/city.metallib"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-city/verify_gpu.mm platform/mac-film-city/CityMetalRenderer.mm platform/mac-film-city/CityLayout.cpp \
    src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp \
    -framework Foundation -framework AppKit -framework Metal -Wl,-dead_strip -o "$build/verify"
"$build/verify" assets "$build/city.metallib" "$output"
