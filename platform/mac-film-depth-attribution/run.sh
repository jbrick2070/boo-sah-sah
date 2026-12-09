#!/bin/bash
# Correctness only. Requires a free M6 GPU and the retained verified source libraries.
set -euo pipefail
cd "$(dirname "$0")/../..";root=$PWD
ray=$(cd "${1:?ray build}" && pwd);raster=$(cd "${2:?raster build}" && pwd);hist=$(cd "${3:?resolve build}" && pwd)
out=${4:?new compact evidence directory};mkdir "$out";out=$(cd "$out" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-depth-attribution.XXXXXX")
cleanup(){ python3 - "$work" <<'PY'
import pathlib,shutil,sys
p=pathlib.Path(sys.argv[1]);assert p.name.startswith('boo-depth-attribution.');shutil.rmtree(p)
PY
}
trap cleanup EXIT
before=$(shasum -a 256 platform/mac-film-mesh/FilmMeshRenderer.mm)
python3 platform/mac-film-depth-attribution/prepare.py "$work"
after=$(shasum -a 256 platform/mac-film-mesh/FilmMeshRenderer.mm)
[[ "$before" == "$after" ]] || { echo 'Production mesh source changed while preparing fixture' >&2;exit 1; }
mkdir "$work/depth" "$work/packet"
export BOO_DEPTH_ATTRIBUTION_DIR="$work/depth" BOO_PROFILE_PACKET="$work/packet"
export GIT_DIR=$(git rev-parse --absolute-git-dir)
bash "$work/checkout/platform/mac-film-quality-sweep/run.sh" "$ray" "$raster" "$hist" "$work/out"
xcrun clang++ -std=c++20 -fobjc-arc -framework Foundation -framework Metal platform/mac-film-ray-profile/PrimaryDepth.mm -o "$work/PrimaryDepth"
"$work/PrimaryDepth" "$work/packet" "$raster/raster.metallib" "$work/primary.r32"
python3 platform/mac-film-depth-attribution/compare.py "$work/depth" "$work/primary.r32" "$work/packet" > "$out/attribution.json"
python3 platform/mac-film-ray-profile/compare_depth.py "$work/packet" "$work/primary.r32" "$out"
python3 platform/mac-film-ray-profile/inspect_packet.py "$work/packet" "$out"
python3 - "$work/packet" "$out/packet.json" <<'PY'
from pathlib import Path
import hashlib,json,sys
root=Path(sys.argv[1]);files={}
for p in sorted(root.iterdir()):
 h=hashlib.sha256()
 with p.open('rb') as f:
  for chunk in iter(lambda:f.read(1024*1024),b''):h.update(chunk)
 files[p.name]={'bytes':p.stat().st_size,'sha256':h.hexdigest()}
Path(sys.argv[2]).write_text(json.dumps({'meta':json.loads((root/'meta.json').read_text()),'files':files},indent=2)+'\n')
PY
cp "$work/out/provenance.json" "$out/provenance.json"
printf 'Compact evidence saved: %s\n' "$out"
