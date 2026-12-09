#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work="${1:?frame work dir}"; query="${2:?verified ray compile dir}"; raster="${3:?raster batch build dir}"
mkdir -p "$work"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -Iinclude platform/mac-film-ray-frame/metal.mm platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp \
    src/render/{bmesh,btex,m1_scene,city_modules}.cpp src/core/baked_physics.cpp -Wl,-dead_strip -framework Metal -framework Foundation -o "$work/frame-metal"
for c in orchid cut29 cut36;do packet="$raster/$c"; kind=cut; if [[ $c == orchid ]];then packet="$raster";kind=opaque;fi
 "$work/frame-metal" "$query" "$raster" "$PWD/assets" "$packet" "$work/$c" "$kind"
done
