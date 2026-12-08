#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
output=${1:-"${TMPDIR:-/tmp}/boo-mesh-probe.png"}
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-mesh-probe.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -c platform/mac-mesh-probe/Probe.metal -o "$build/probe.air"
xcrun metallib "$build/probe.air" -o "$build/probe.metallib"
for source in platform/mac-mesh-probe/Bridge.cpp src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp; do
    object="$build/$(basename "${source%.cpp}").o"
    xcrun clang++ -std=c++20 -O2 -ffunction-sections -fdata-sections -Iinclude -c "$source" -o "$object"
done
xcrun swiftc -O -import-objc-header platform/mac-mesh-probe/Bridge.h platform/mac-mesh-probe/main.swift \
    "$build/Bridge.o" "$build/bmesh.o" "$build/m1_scene.o" "$build/city_modules.o" \
    -lc++ -Xlinker -dead_strip -o "$build/probe"
"$build/probe" assets/meshes/glass_orchid_hero.bmesh "$build/probe.metallib" "$output"
