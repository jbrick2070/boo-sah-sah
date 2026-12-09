#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
ray=$(cd "${1:?ray build}" && pwd);raster=$(cd "${2:?raster build}" && pwd);hist=$(cd "${3:?spatial build}" && pwd)
out=${4:?new output directory};mkdir -p "$out";out=$(cd "$out" && pwd);[[ ! -f "$out/frames.jsonl" ]]
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-source-sweep.XXXXXX");trap 'find "$w" -depth -delete' EXIT
python3 - "$out/provenance.json" "$ray" "$raster" "$hist" <<'PROVENANCE'
import hashlib,json,platform,subprocess,sys
from pathlib import Path
out,ray,raster,hist=map(Path,sys.argv[1:]);files={}
for label,folder,names in [('ray',ray,['PSRay.metallib','slots.json']),('raster',raster,['raster.metallib','metal-bindings.json']),('resolve',hist,['history.metallib','bindings.json'])]:
    for name in names:files[label+'/'+name]=hashlib.sha256((folder/name).read_bytes()).hexdigest()
for p in ['platform/mac-director-probe/madame_n_director.mlmodel','platform/mac-film-integration/FilmPipeline.swift','platform/mac-film-quality-sweep/main.swift','assets/cues/film_360s.json']:
    files[p]=hashlib.sha256(Path(p).read_bytes()).hexdigest()
git=lambda *a:subprocess.check_output(['git',*a],text=True).strip()
out.write_text(json.dumps({'checkout':git('rev-parse','HEAD'),'macOS':subprocess.check_output(['sw_vers'],text=True).strip().splitlines(),'xcode':subprocess.check_output(['xcodebuild','-version'],text=True).strip().splitlines(),'sha256':files},indent=2)+'\n')
PROVENANCE
xcrun clang++ -std=c++20 -O2 -Iinclude -ffunction-sections -fdata-sections -Wl,-dead_strip platform/mac-film-quality-sweep/bands.cpp src/audio/engine.cpp -o "$w/bands"
for sec in 32 86 105 148 154 175 196 250 298 350;do "$w/bands" "$sec" 80 >>"$w/bands.csv";done
export BOO_BUILD_ORIGINAL_RAYS=1 BOO_TEST_ORIGINAL_RAYS=1 BOO_TEST_QUALITY_SWEEP=1 BOO_SWEEP_BANDS="$w/bands.csv" BOO_SWEEP_OUTPUT="$out"
export BOO_ORIGINAL_RAY_DIR="$ray" BOO_ORIGINAL_OPAQUE_DIR="$raster" BOO_ORIGINAL_RAY_RESOLVE_DIR="$hist" BOO_ALLOW_PARTIAL_RAY_SCENE=1 BOO_ORIGINAL_RAY_PIPELINE=1 BOO_ORIGINAL_PATH_LEVEL=3
export BOO_ORIGINAL_CITY=1 BOO_ORIGINAL_CITY_RAYS=1 BOO_ORIGINAL_CITY_MOTION=1 BOO_ORIGINAL_FACADES=1 BOO_ORIGINAL_GLASS=1 BOO_ORIGINAL_GLASS_EXTENDED=1 BOO_ORIGINAL_WETNESS=1
# Synchronous source city selection avoids a second independent cache in this scheduling measurement.
export BOO_ORIGINAL_CITY_CACHE=0
bash platform/mac-film-integration/verify.sh
