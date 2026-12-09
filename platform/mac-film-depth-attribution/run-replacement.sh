#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
ray=$(cd "${1:?verified ray build}" && pwd)
raster=$(cd "${2:?verified raster build}" && pwd)
history=$(cd "${3:?verified history build}" && pwd)
out="${4:?new report directory}"
mkdir "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-taipei-part7.XXXXXX")
trap 'find "$work" -depth -delete' EXIT
python3 platform/mac-film-depth-attribution/prepare-replacement.py "$work"
shasum -a 256 platform/mac-film-depth-attribution/prepare-replacement.py \
    platform/mac-film-depth-attribution/replacement.swift.inc > "$out/fixture-sha256.txt"
export BOO_ORIGINAL_PRACTICAL_LIGHTS=0
export GIT_DIR=$(git rev-parse --absolute-git-dir)
bash "$work/checkout/platform/mac-film-quality-sweep/run.sh" "$ray" "$raster" "$history" "$out"
