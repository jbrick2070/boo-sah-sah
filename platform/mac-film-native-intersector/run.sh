#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
w=${1:?new private run directory};mode=${2:?identity or paired};ray=$(cd "${3:?ray build}" && pwd);raster=$(cd "${4:?raster build}" && pwd);history=$(cd "${5:?history build}" && pwd)
export BOO_SPECIALIZED_LIB=$(cd "$(dirname "${6:?native metallib}")" && pwd)/$(basename "$6")
export GIT_DIR=$(git rev-parse --absolute-git-dir)
unset BOO_PROFILE_PACKET
python3 platform/mac-film-native-intersector/prepare.py "$w" "$mode"
bash "$w/checkout/platform/mac-film-quality-sweep/run.sh" "$ray" "$raster" "$history" "$w/out"
