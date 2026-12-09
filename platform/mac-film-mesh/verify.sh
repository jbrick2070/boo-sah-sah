#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
output=${1:-"${TMPDIR:-/tmp}/boo-film-mesh.png"}
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-mesh.XXXXXX")
trap 'rm -rf "$build"' EXIT
python3 platform/mac-film-mesh/extract-orchid-reference.py "$build/orchid-reference.cpp"
xcrun clang++ -std=c++20 -O2 -ffunction-sections -fdata-sections -Iinclude -Iplatform/mac-film-mesh \
    platform/mac-film-mesh/verify_hero_pose.cpp "$build/orchid-reference.cpp" src/render/m1_scene.cpp src/render/city_modules.cpp \
    -Wl,-dead_strip -o "$build/verify-hero-pose"
"$build/verify-hero-pose"
xcrun metal -c platform/mac-film-mesh/FilmMesh.metal -o "$build/film.air"
xcrun metallib "$build/film.air" -o "$build/film.metallib"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-mesh/verify.mm platform/mac-film-mesh/FilmMeshRenderer.mm \
    platform/mac-film-city/CityLayout.cpp src/render/bmesh.cpp src/render/btex.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp src/render/baked_cloth.cpp \
    -framework Foundation -framework AppKit -framework Metal -Wl,-dead_strip -o "$build/verify"
"$build/verify" assets "$build/film.metallib" "$output"
bash platform/mac-film-mesh/verify-cutout.sh
