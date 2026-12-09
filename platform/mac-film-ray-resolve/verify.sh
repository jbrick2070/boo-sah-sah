#!/bin/bash
set -euo pipefail
if [[ $# != 4 ]]; then echo "Usage: $0 <ray dir> <raster dir> <history build dir> <new JSON output>" >&2; exit 2; fi
ray=$(cd "$1" && pwd);raster=$(cd "$2" && pwd);history=$(cd "$3" && pwd)
output=$(python3 -c 'import pathlib,sys; print(pathlib.Path(sys.argv[1]).resolve())' "$4"); [[ ! -e "$output" ]]
cd "$(dirname "$0")";w=$(mktemp -d "${TMPDIR:-/tmp}/boo-ray-split.XXXXXX")
trap 'find "$w" -depth -delete' EXIT
python3 ../mac-film-history/check-build.py "$history" "$w/sources.json"
bash render-inputs.sh "$w" "$ray" "$raster"
xcrun swiftc -O ../mac-film-history/History.swift SourceRayResolve.swift main.swift -o "$w/test"
"$w/test" "$history/history.metallib" "$w"
python3 compare.py "$w" "$output"
