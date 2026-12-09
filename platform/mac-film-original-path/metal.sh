#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="${1:?private workdir}"; ray="${2:?ray output}"; raster="${3:?source raster output}"
python3 platform/mac-film-original-path/prepare.py "$work" "$ray" "$raster"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -Iinclude -Iplatform/mac-film-shader-batch "$work/path.mm" platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp src/render/{bmesh,btex,m1_scene,city_modules}.cpp src/core/baked_physics.cpp -Wl,-dead_strip -framework Metal -framework Foundation -o "$work/path-metal"
while read -r name; do
 kind=opaque; [[ $name != cut* ]] || kind=cut
 "$work/path-metal" "$ray" "$raster" "$PWD/assets" "$work/$name" "$work/$name" "$kind"
done < "$work/cases.txt"
