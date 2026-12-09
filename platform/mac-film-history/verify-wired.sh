#!/bin/bash
# Rebuild the source stages and compare both GPUs. Keep only compact evidence.
set -euo pipefail
if [[ $# != 3 ]]; then echo "Usage: $0 <verified ray build> <verified raster/packet build> <new evidence directory>" >&2; exit 2; fi
ray=$(cd "$1" && pwd); raster=$(cd "$2" && pwd)
dest=$(python3 -c 'import pathlib,sys;print(pathlib.Path(sys.argv[1]).resolve())' "$3")
if [[ -e "$dest" ]]; then echo "Choose a new evidence directory" >&2; exit 2; fi
cd "$(dirname "$0")"
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-history-test.XXXXXX")
batch=$(mktemp -d "${TMPDIR:-/tmp}/boo-history-batch.XXXXXX")
trap 'rm -rf -- "$work" "$batch"' EXIT
export PYTHONDONTWRITEBYTECODE=1
bash compile-wired.sh "$batch"
bash render-inputs.sh "$work" "$ray" "$raster"
python3 inputs.py "$work"
xcrun swiftc -O History.swift main.swift -o "$work/metal"
"$work/metal" "$batch/build/history.metallib" "$work"
bash windows.sh "$work" "$batch/build"
python3 compare.py "$work" "$batch" "$work/evidence"
mkdir -p "$(dirname "$dest")"; mkdir "$dest"
cp "$work/evidence/"{comparison.json,orchid.png} "$dest/"
printf 'PASS source temporal and spatial shader comparison. Evidence in %s\n' "$dest"
