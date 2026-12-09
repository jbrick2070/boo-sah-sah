#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# -eq 1 ]] || { echo 'Usage: verify.sh <validated shader batch build>' >&2; exit 2; }
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-facade.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude \
 platform/mac-film-media-facade/verify.mm platform/mac-scene-evaluator/ScenePackets.cpp src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp \
 -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/verify"
for kit in 0 1 2; do "$build/verify" "$1" "$1/facade$kit" "$kit"; done
