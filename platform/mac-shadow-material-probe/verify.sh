#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-shadow-material.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -c platform/mac-shadow-material-probe/DirectAmbient.metal -o "$build/material.air"
xcrun metal -std=metal4.0 -c platform/mac-shadow-mask/FilmShadowMask.metal -o "$build/shadow.air"
xcrun metallib "$build/material.air" "$build/shadow.air" -o "$build/test.metallib"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-shadow-material-probe/verify.mm platform/mac-shadow-mask/FilmShadowMask.mm platform/mac-film-mesh/FilmMeshRenderer.mm \
    platform/mac-film-city/CityLayout.cpp src/render/bmesh.cpp src/render/btex.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp src/render/baked_cloth.cpp \
    -framework Foundation -framework AppKit -framework Metal -Wl,-dead_strip -o "$build/verify"
"$build/verify" assets "$build/test.metallib" "${1:-$build/shaded.png}"
