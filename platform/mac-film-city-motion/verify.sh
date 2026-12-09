#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-motion.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-film-city-motion/extract-reference.py "$build/reference.cpp"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Iplatform/mac-film-city-motion \
 platform/mac-film-city-motion/verify.cpp "$build/reference.cpp" src/render/m1_scene.cpp src/render/city_modules.cpp src/render/bmesh.cpp \
 -Wl,-dead_strip -o "$build/verify"
"$build/verify"
