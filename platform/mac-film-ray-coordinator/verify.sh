#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
m=platform/mac-film-ray-coordinator
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-ray-coordinator.XXXXXX")
trap 'rm -rf "$w"' EXIT
# Match the production ambient ray's minimum distance for the independent hit query.
sed 's/r.min_distance = 0.00001f;/r.min_distance = 0.008f;/' platform/mac-film-ray-atlas/Probe.metal > "$w/probe.metal"
grep -q 'r.min_distance = 0.008f;' "$w/probe.metal"
xcrun -sdk macosx metal -std=metal3.1 -c "$w/probe.metal" -o "$w/probe.air"
xcrun -sdk macosx metallib "$w/probe.air" -o "$w/probe.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffp-contract=off -DBOO_RAY_COORDINATOR_TEST -ffunction-sections -fdata-sections -Wl,-dead_strip -Iinclude \
 "$m/Coordinator.mm" "$m/verify.mm" platform/mac-film-ray-atlas/RayAtlas.mm platform/mac-film-scene-constants/FilmSceneConstants.cpp \
 platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-city/CityLayout.cpp src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp src/audio/audio_reactive.cpp \
 -framework Foundation -framework Metal -o "$w/verify"
mkdir -p "$w/missing/physics"; ln -s "$PWD/assets/meshes" "$w/missing/meshes"
ln -s "$PWD/assets/physics/taipei_damper.bphys" "$w/missing/physics/taipei_damper.bphys"
"$w/verify" "$w" "$@"
