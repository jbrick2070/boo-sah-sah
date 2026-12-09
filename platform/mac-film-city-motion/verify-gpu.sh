#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-motion-gpu.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude \
 platform/mac-film-city-motion/verify-gpu.mm src/render/m1_scene.cpp src/render/city_modules.cpp src/render/bmesh.cpp \
 -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/verify"
"$build/verify"
