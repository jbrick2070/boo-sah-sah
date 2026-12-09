#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-path-scene.XXXXXX")
trap 'rm -r "$w"' EXIT
xcrun clang++ -std=c++20 -Iinclude platform/mac-film-original-path/check-options.cpp -o "$w/options"
"$w/options"
python3 platform/mac-film-original-path/scene-probe.py "$w"
BOO_PATH_ROOT="$PWD" bash "$w/build.sh" "${1:?raster shader build}" "${2:?ray shader output}" "$w"
