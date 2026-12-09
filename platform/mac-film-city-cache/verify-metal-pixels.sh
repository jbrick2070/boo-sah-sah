#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
shader="${1:?Usage: verify-metal-pixels.sh verified-shader-build}"
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-lease-pixels.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 platform/mac-film-original-city/extract-instance.py --check
python3 platform/mac-film-city-cache/gen-metal-fixture.py "$work/fixture.mm"
sources=(platform/mac-film-original-city/CityPacking.cpp platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp src/render/bmesh.cpp src/render/btex.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp)
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -pthread -ffunction-sections -fdata-sections -Iinclude -Iplatform/mac-film-original-city platform/mac-film-original-city/fixture.mm "${sources[@]}" -Wl,-dead_strip -framework Metal -framework Foundation -o "$work/reference"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -pthread -ffunction-sections -fdata-sections -Iinclude -Iplatform/mac-film-original-city "$work/fixture.mm" platform/mac-film-city-cache/CityCache.cpp platform/mac-film-city-cache/MetalCityBuffers.mm "${sources[@]}" -Wl,-dead_strip -framework Metal -framework Foundation -o "$work/leased"
for t in 30 250 350; do
    "$work/reference" assets "$shader" "$work/ref-$t" "$t"
    "$work/leased" assets "$shader" "$work/lease-$t" "$t"
    cmp "$work/ref-$t/orchid-beauty.rgb32f" "$work/lease-$t/orchid-beauty.rgb32f"
    cmp "$work/ref-$t/orchid-distance.r32f" "$work/lease-$t/orchid-distance.r32f"
    printf 'PASS leased city buffers match source fixture at %ss\n' "$t"
done
