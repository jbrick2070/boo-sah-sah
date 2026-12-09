#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../..";root="$PWD"
mode=${1:?capture, paired or identity};ray=$(cd "${2:?ray build}" && pwd);raster=$(cd "${3:?raster build}" && pwd);hist=$(cd "${4:?history build}" && pwd)
work=${5:?new private scratch directory};mkdir "$work";work=$(cd "$work" && pwd)
case "$mode" in
 capture) mkdir "$work/packet";export BOO_PROFILE_PACKET="$work/packet";unset BOO_SPECIALIZED_LIB;python3 platform/mac-film-ray-profile/prepare.py "$work";;
 paired|identity) variant=${6:?verified variant.metallib};export BOO_SPECIALIZED_LIB=$(cd "$(dirname "$variant")" && pwd)/$(basename "$variant");unset BOO_PROFILE_PACKET;python3 platform/mac-film-ray-profile/prepare.py "$work" "$mode";;
 *)echo 'Unsupported diagnostic mode' >&2;exit 2;;
esac
export GIT_DIR=$(git rev-parse --absolute-git-dir)
bash "$work/checkout/platform/mac-film-quality-sweep/run.sh" "$ray" "$raster" "$hist" "$work/out"
