#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
probe_ray=$(cd "${1:?verified ray build}" && pwd)
probe_raster=$(cd "${2:?verified raster build}" && pwd)
probe_history=$(cd "${3:?verified history build}" && pwd)
export BOO_PATH_REPLAY_LIBRARY=$(cd "$(dirname "${4:?capture library}")" && pwd)/$(basename "$4")
out="${5:?new report folder}"
mkdir "$out"
out=$(cd "$out" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-rays-replay.XXXXXX")
trap 'find "$work" -depth -delete' EXIT
python3 platform/mac-film-ray-scheduling/prepare.py "$work"
export GIT_DIR=$(git rev-parse --absolute-git-dir)
export BOO_ORIGINAL_PRACTICAL_LIGHTS=0
unset BOO_PATH_REPLAY_OUTPUT BOO_PROFILE_PACKET BOO_SPECIALIZED_LIB
bash "$work/checkout/platform/mac-film-quality-sweep/run.sh" "$probe_ray" "$probe_raster" "$probe_history" "$out"
