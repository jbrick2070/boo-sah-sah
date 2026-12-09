#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
ray=$(cd "${1:?verified ray build}" && pwd)
raster=$(cd "${2:?verified raster build}" && pwd)
history=$(cd "${3:?verified spatial build}" && pwd)
library=${4:?trace metallib}
export BOO_DIFFUSE_PROBE_LIBRARY=$(cd "$(dirname "$library")" && pwd)/$(basename "$library")
[[ -f "$BOO_DIFFUSE_PROBE_LIBRARY" ]]
out=${5:?new report directory}
mkdir "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-diffuse-trace.XXXXXX")
trap 'find "$work" -depth -delete' EXIT
python3 platform/mac-film-ray-profile/diffuse-probe/prepare.py "$work"
export GIT_DIR=$(git rev-parse --absolute-git-dir)
export BOO_ORIGINAL_PRACTICAL_LIGHTS=0
unset BOO_PROFILE_AS_POLICY BOO_PROFILE_AS_RECEIPT BOO_PROFILE_PACKET BOO_SPECIALIZED_LIB
unset BOO_DIFFUSE_PROBE_REPORT BOO_DIFFUSE_PROBE_REVERSE_DESCRIPTORS
bash "$work/checkout/platform/mac-film-quality-sweep/run.sh" "$ray" "$raster" "$history" "$out"
