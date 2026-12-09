#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
m=platform/mac-film-ray-vehicles
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-ray-vehicles.XXXXXX")
trap 'rm -rf "$w"' EXIT
python3 "$m/extract.py" --check
python3 platform/mac-scene-evaluator/extract-transform-reference.py "$w/transform.cpp"
# Expose the optional second Taipei airliner in the unchanged Windows method to this oracle.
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
# Match the source ambient shader tMin for a direct independent hardware comparison.
sed 's/r.min_distance = 0.00001f;/r.min_distance = 0.008f;/' platform/mac-film-ray-atlas/Probe.metal > "$w/ambient.metal"
grep -q 'r.min_distance = 0.008f;' "$w/ambient.metal"
xcrun -sdk macosx metal -std=metal3.1 -c "$w/ambient.metal" -o "$w/ambient.air"
xcrun -sdk macosx metallib "$w/ambient.air" -o "$w/ambient.metallib"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Wl,-dead_strip -Iinclude \
    "$m/Vehicles.mm" "$m/verify.mm" "$w/transform.cpp" "$w/selector.cpp" platform/mac-film-ray-atlas/RayAtlas.mm platform/mac-film-ray-coordinator/Coordinator.mm \
    platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-city/CityLayout.cpp platform/mac-film-scene-constants/FilmSceneConstants.cpp \
    src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp src/audio/audio_reactive.cpp -framework Foundation -framework Metal -o "$w/verify"
"$w/verify" "$w" "$@"

if [[ $# -gt 0 ]]; then
    xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Wl,-dead_strip -Iinclude \
        "$m/Vehicles.mm" "$m/verify-city-motion.mm" "$w/transform.cpp" "$w/selector.cpp" platform/mac-film-ray-atlas/RayAtlas.mm platform/mac-film-ray-coordinator/Coordinator.mm \
        platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-city/CityLayout.cpp platform/mac-film-scene-constants/FilmSceneConstants.cpp \
        src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp src/audio/audio_reactive.cpp -framework Foundation -framework Metal -o "$w/verify-city-motion"
    "$w/verify-city-motion" "$w" "$1"
fi
