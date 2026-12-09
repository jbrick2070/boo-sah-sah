#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
w=$1; ray=$2; raster=$3
python3 platform/mac-film-ray-resolve/render-inputs.py "$w" "$ray" "$raster"
xcrun clang++ -std=c++20 -fobjc-arc -O2 -ffp-contract=off -Iinclude -Iplatform/mac-film-shader-batch "$w/frame.mm" platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp src/render/{bmesh,btex,m1_scene,city_modules}.cpp src/core/baked_physics.cpp -Wl,-dead_strip -framework Metal -framework Foundation -o "$w/frame"
for seed in 0 1 2; do for kind in full split; do p="$w/$kind$seed"; "$w/frame" "$ray" "$raster" "$PWD/assets" "$p" "$p" opaque; done; done
