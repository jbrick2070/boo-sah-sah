#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
w="${1:?private workdir}";ray="${2:?verified ray shader directory}";raster="${3:?verified original raster build and eleven orchid packets}"
mkdir -p "$w/scene-packet"
for n in vertices indices offsets counts instances; do ln -s "$(cd "$raster" && pwd)/orchid-$n.bin" "$w/scene-packet/orchid-$n.bin"; done
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -Iinclude platform/mac-film-ray-frame/metal.mm platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp src/render/{bmesh,btex,m1_scene,city_modules}.cpp src/core/baked_physics.cpp -Wl,-dead_strip -framework Metal -framework Foundation -o "$w/frame-metal"
for seed in 0 1 2; do
 python3 - "$raster/orchid-scene.bin" "$w/scene-packet/orchid-scene.bin" "$seed" <<'PY'
import sys,pathlib,struct
v=bytearray(pathlib.Path(sys.argv[1]).read_bytes());assert len(v)==160 and struct.unpack_from('<I',v,132)[0]==0
struct.pack_into('<I',v,76,1);struct.pack_into('<II',v,128,int(sys.argv[3]),(3<<15)|(1<<17))
pathlib.Path(sys.argv[2]).write_bytes(v)
PY
 "$w/frame-metal" "$ray" "$raster" "$PWD/assets" "$w/scene-packet" "$w/film$seed" opaque
done
