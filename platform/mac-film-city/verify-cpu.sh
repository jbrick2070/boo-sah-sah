#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-city.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-city/verify_cpu.cpp platform/mac-film-city/CityLayout.cpp \
    src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp \
    -Wl,-dead_strip -o "$build/verify"
"$build/verify" assets
