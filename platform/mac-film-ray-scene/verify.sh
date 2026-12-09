#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-ray-scene.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -std=metal4.0 -c platform/mac-film-ray-scene/RayScene.metal -o "$build/ray.air"
xcrun metal -c platform/mac-film-mesh/FilmMesh.metal -o "$build/mesh.air"
xcrun metallib "$build/ray.air" "$build/mesh.air" -o "$build/ray.metallib"
for source in src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/render/btex.cpp src/core/baked_physics.cpp src/render/baked_cloth.cpp platform/mac-film-city/CityLayout.cpp platform/mac-film-ray-scene/SceneSnapshot.cpp; do
    object="$build/$(basename "${source%.cpp}").o"
    xcrun clang++ -std=c++20 -O2 -ffunction-sections -fdata-sections -Iinclude -c "$source" -o "$object"
done
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-ray-scene/verify.mm platform/mac-film-ray-scene/RayScene.mm platform/mac-film-mesh/FilmMeshRenderer.mm "$build/bmesh.o" "$build/m1_scene.o" "$build/city_modules.o" "$build/btex.o" "$build/baked_physics.o" "$build/baked_cloth.o" "$build/CityLayout.o" "$build/SceneSnapshot.o" \
    -Wl,-dead_strip -framework Foundation -framework Metal -o "$build/verify"
"$build/verify" assets "$build/ray.metallib"
