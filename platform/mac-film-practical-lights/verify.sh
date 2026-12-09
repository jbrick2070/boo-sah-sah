#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-practical-lights.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -c platform/mac-film-practical-lights/Probe.metal -o "$build/probe.air"
xcrun metallib "$build/probe.air" -o "$build/probe.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude \
  platform/mac-film-practical-lights/verify.mm \
  platform/mac-scene-evaluator/ScenePackets.cpp src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp \
  -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/verify"
mkdir -p "$build/no-basin/meshes"
ln -s "$PWD/assets/physics" "$build/no-basin/physics"
for name in shanghai_trestle shenzhen_evtol taipei_101_hero glass_orchid_hero enamel_cathedral microbial_sanctuary dawn_alcove; do
    ln -s "$PWD/assets/meshes/$name.bmesh" "$build/no-basin/meshes/$name.bmesh"
done
"$build/verify" "$build/probe.metallib" "$build/no-basin"
