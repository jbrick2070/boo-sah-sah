#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
m=platform/mac-film-ray-atlas
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-ray-atlas.XXXXXX")
trap 'rm -rf "$w"' EXIT
python3 "$m/check-source.py"
python3 platform/mac-film-original-city/extract-instance.py --check
python3 platform/mac-scene-evaluator/extract-source.py --check
xcrun -sdk macosx metal -std=metal3.1 -c "$m/Probe.metal" -o "$w/probe.air"
xcrun -sdk macosx metallib "$w/probe.air" -o "$w/probe.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffp-contract=off -ffunction-sections -fdata-sections -Wl,-dead_strip -Iinclude "$m/RayAtlas.mm" "$m/verify.mm" platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-city/CityLayout.cpp src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp -framework Foundation -framework Metal -o "$w/verify"
if [[ $# == 2 ]]; then
    ln -s "$1" "$w/out"
    bash platform/mac-film-ray-query/verify-metal.sh "$w" "$2"
    "$w/verify" assets "$w" alpha
elif [[ $# == 0 ]]; then
    "$w/verify" assets "$w"
else
    echo "usage: $0 [compiled ray library directory and raster batch build directory]" >&2; exit 2
fi
