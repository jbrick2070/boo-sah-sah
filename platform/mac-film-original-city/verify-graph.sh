#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
shader="${1:?Usage: verify-graph.sh verified-shader-build}"
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-graph.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 platform/mac-film-original-city/extract-instance.py --check
sources=(platform/mac-film-city-cache/CityCache.cpp platform/mac-film-city-cache/MetalCityBuffers.mm platform/mac-film-city-cache/ExactCityController.mm platform/mac-film-original-city/CityPacking.cpp platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp src/render/bmesh.cpp src/render/btex.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp)
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude platform/mac-film-original-city/fixture.mm "${sources[@]}" -Wl,-dead_strip -framework Metal -framework Foundation -o "$work/fixture"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude platform/mac-film-original-city/verify-graph.mm platform/mac-film-original-graph/OriginalOpaqueRenderer.mm "${sources[@]}" -Wl,-dead_strip -framework Metal -framework Foundation -o "$work/verify"
"$work/fixture" assets "$shader" "$work/reference" 250
"$work/verify" assets "$shader" "$work"
cmp "$work/bridge-city.rgb32f" "$work/reference/orchid-beauty.rgb32f"
cmp "$work/bridge-city.r32f" "$work/reference/orchid-distance.r32f"
printf 'PASS graph city draw matches independently verified Metal fixture byte for byte\n'
