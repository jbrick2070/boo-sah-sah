#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-metal.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 platform/mac-film-original-city/extract-instance.py --check
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -pthread -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-city-cache/verify-metal-lifetime.mm platform/mac-film-city-cache/MetalCityBuffers.mm platform/mac-film-city-cache/CityCache.cpp \
    platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp \
    src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp \
    -Wl,-dead_strip -framework Metal -framework Foundation -o "$work/verify"
"$work/verify" assets
