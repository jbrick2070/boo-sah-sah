#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-shanghai-sky.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-film-shanghai-sky/generate_tables.py --check
xcrun metal -c platform/mac-film-shanghai-sky/ShanghaiSky.metal -o "$build/sky.air"
xcrun metal -c platform/mac-taipei/generated/fullscreen.metal -o "$build/fullscreen.air"
xcrun metallib "$build/sky.air" "$build/fullscreen.air" -o "$build/sky.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-shanghai-sky/verify.mm src/render/m1_scene.cpp src/render/city_modules.cpp \
    -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/verify"
"$build/verify" "$build/sky.metallib"
