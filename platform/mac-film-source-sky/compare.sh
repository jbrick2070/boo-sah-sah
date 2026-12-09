#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $# -eq 1 && -f "$1/raster.metallib" && -f "$1/metal-bindings.json" ]] || { printf 'usage: %s <shader-build-dir>\n' "$0" >&2; exit 2; }
python3 - "$1/metal-bindings.json" <<'PY'
import json,sys
b=json.load(open(sys.argv[1])); want={'Scene':['buffer',0],'tensorField':['texture',0],'gEnvHdrTex':['texture',1],'linearClamp':['sampler',0],'equirectSampler':['sampler',1]}
if b.get('PSSky')!=want or b.get('VSSky')!={}: raise SystemExit('Unexpected sky resource ABI')
PY
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-source-sky.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -c platform/mac-film-shenzhen-sky/ShenzhenSky.metal -o "$build/sky.air"
xcrun metal -c platform/mac-taipei/generated/fullscreen.metal -o "$build/fullscreen.air"
xcrun metallib "$build/sky.air" "$build/fullscreen.air" -o "$build/sky.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude \
  platform/mac-film-source-sky/compare.mm platform/mac-film-scene-constants/FilmSceneConstants.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/audio/audio_reactive.cpp \
  -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/compare"
"$build/compare" "$1/raster.metallib" "$build/sky.metallib"
