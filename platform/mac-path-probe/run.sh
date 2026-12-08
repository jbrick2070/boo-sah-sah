#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-path-probe.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -std=metal4.0 -c platform/mac-path-probe/path.metal -o "$build/path.air"
xcrun metallib "$build/path.air" -o "$build/path.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-path-probe/probe.mm src/render/bmesh.cpp src/render/btex.cpp src/render/m1_scene.cpp src/render/city_modules.cpp \
    -framework Foundation -framework AppKit -framework Metal -Wl,-dead_strip -o "$build/probe"
"$build/probe" assets "$build/path.metallib" "${1:-$build/path.png}"
