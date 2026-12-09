#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
m=platform/mac-film-ray-parcel
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-ray-parcel.XXXXXX")
trap 'python3 - "$w" <<"PY"
import shutil,sys
shutil.rmtree(sys.argv[1])
PY' EXIT
python3 "$m/extract.py" --check
python3 platform/mac-scene-evaluator/extract-transform-reference.py "$w/transform.cpp"
python3 - "$w/transform.cpp" <<'PY'
import sys,pathlib
p=pathlib.Path(sys.argv[1]);s=p.read_text()
for a,b in [('const BakedPhysics& physics,float* rows) {','const BakedPhysics& physics,float* rows,bool opposite) {'),('.transform(p,frame,time);','.transform(p,frame,time,opposite);')]:
 assert s.count(a)==1;s=s.replace(a,b)
p.write_text(s)
PY
python3 platform/mac-scene-evaluator/extract-test-reference.py "$w/selector.cpp"
xcrun -sdk macosx metal -std=metal3.1 -c platform/mac-film-ray-atlas/Probe.metal -o "$w/probe.air"
xcrun -sdk macosx metallib "$w/probe.air" -o "$w/probe.metallib"
python3 - "$w/ambient.metal" <<'PY'
import pathlib,sys
s=pathlib.Path('platform/mac-film-ray-atlas/Probe.metal').read_text()
a='r.min_distance = 0.00001f;';b='r.min_distance = 0.008f;'
assert a in s;pathlib.Path(sys.argv[1]).write_text(s.replace(a,b))
PY
xcrun -sdk macosx metal -std=metal3.1 -c "$w/ambient.metal" -o "$w/ambient.air"
xcrun -sdk macosx metallib "$w/ambient.air" -o "$w/ambient.metallib"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Wl,-dead_strip -Iinclude \
 "$m/Parcel.mm" platform/mac-film-ray-vehicles/Vehicles.mm "$m/verify.mm" "$w/transform.cpp" "$w/selector.cpp" platform/mac-film-ray-atlas/RayAtlas.mm platform/mac-film-ray-coordinator/Coordinator.mm \
 platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-city/CityLayout.cpp platform/mac-film-scene-constants/FilmSceneConstants.cpp \
 src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp src/audio/audio_reactive.cpp -framework Foundation -framework Metal -o "$w/verify"
"$w/verify" "$w" "${1:?original ray shader directory}"
