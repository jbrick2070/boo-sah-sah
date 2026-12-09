#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
shader="${1:?Usage: verify.sh verified-shader-build}"
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-original-graph.XXXXXX")
trap 'rm -rf "$work"' EXIT
for name in raster.metallib metal-bindings.json d3d.rgba16f d3d-distance.r32f d3d-dof.r32f; do
    test -f "$shader/$name" || { echo "Missing $shader/$name; run the wired shader batch first" >&2; exit 1; }
done
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-original-graph/verify.mm platform/mac-film-original-graph/OriginalOpaqueRenderer.mm \
    platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-original-city/CityPacking.cpp platform/mac-film-city-cache/CityCache.cpp platform/mac-film-city-cache/MetalCityBuffers.mm platform/mac-film-city-cache/ExactCityController.mm platform/mac-film-integration/Progress.cpp \
    src/render/bmesh.cpp src/render/btex.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp \
    -Wl,-dead_strip -framework Metal -framework Foundation -o "$work/verify"
"$work/verify" assets "$shader" "$work"
cp "$shader"/d3d.rgba16f "$shader"/d3d-distance.r32f "$shader"/d3d-dof.r32f "$work/"
python3 platform/mac-film-shader-batch/compare-mesh.py "$work"
python3 - "$work/mesh-comparison.json" <<'PY'
import json,sys
j=json.load(open(sys.argv[1])); c=j['linear_hdr_rgb']; d=j['distance']
assert j['coverage_disagreement']==0 and j['metal_pixels']>500, 'Coverage differs from D3D reference'
assert c['mean']<.001 and c['p99']<.01 and c['max']<.05, 'HDR differs from D3D reference'
assert d['mean']<.00001 and d['p99']<.0001 and d['max']<.005, 'Distance differs from D3D reference'
print('PASS original bridge vs wired D3D reference (coverage, HDR, distance)')
PY
