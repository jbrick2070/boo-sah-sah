#!/bin/bash
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
ray=$(cd "${1:?verified ray shader output}" && pwd)
raster=$(cd "${2:?original raster batch with orchid/cut29 packets}" && pwd)
out="${3:?new output directory for compact evidence}"
[[ ! -e "$out" && ! -L "$out" ]] || { echo "Evidence destination already exists: $out" >&2; exit 2; }
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-path-frame.XXXXXX")
trap 'rm -r "$w"' EXIT
bash "$here/metal.sh" "$w" "$ray" "$raster"
bash "$here/windows.sh" "$w" "$ray" "$raster"
python3 "$here/compare.py" "$w" "$out"
