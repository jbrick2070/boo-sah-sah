#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
shader="${1:?Usage: verify.sh verified-shader-build [capture-directory]}"
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-verify.XXXXXX")
trap 'rm -rf "$work"' EXIT
output="${2:-$work/output}"
mkdir -p "$output"
python3 platform/mac-film-original-city/extract-instance.py --check
sources=(platform/mac-film-original-city/CityPacking.cpp platform/mac-scene-evaluator/ScenePackets.cpp
 platform/mac-film-integration/Progress.cpp src/render/bmesh.cpp src/render/m1_scene.cpp
 src/render/city_modules.cpp src/core/baked_physics.cpp)
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-original-city/verify-packing.cpp "${sources[@]}" -Wl,-dead_strip -o "$work/verify-packing"
"$work/verify-packing" assets
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-original-city/fixture.mm "${sources[@]}" src/render/btex.cpp \
    -Wl,-dead_strip -framework Metal -framework Foundation -o "$work/fixture"
"$work/fixture" assets "$shader" "$output/taipei" 30
"$work/fixture" assets "$shader" "$output/shenzhen" 250
if [[ $# -ge 2 ]]; then printf 'City packet captures: %s\n' "$output"; fi
