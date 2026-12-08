#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-shadow.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -std=metal4.0 -c platform/mac-shadow-probe/probe.metal -o "$build/probe.air"
xcrun metallib "$build/probe.air" -o "$build/probe.metallib"
for source in src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp; do
    object="$build/$(basename "${source%.cpp}").o"
    xcrun clang++ -std=c++20 -O2 -ffunction-sections -fdata-sections -Iinclude -c "$source" -o "$object"
done
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Wall -Wextra -Werror -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-shadow-probe/probe.mm "$build/bmesh.o" "$build/m1_scene.o" "$build/city_modules.o" \
    -Wl,-dead_strip -framework Foundation -framework AppKit -framework Metal -o "$build/probe"
"$build/probe" assets/meshes/glass_orchid_hero.bmesh assets/meshes/enamel_cathedral.bmesh \
    "$build/probe.metallib" "${1:-$build/shadow.png}"
