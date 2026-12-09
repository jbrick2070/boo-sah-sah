#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"; m="$PWD"; root="$(cd ../.. && pwd)"
work="${1:?compiled ray work directory}"; batch="${2:?retained raster batch build directory}"
xcrun clang++ -std=c++20 -O2 -fobjc-arc "$m/metal.mm" -framework Metal -framework Foundation -o "$work/ray-metal"
xcrun clang++ -std=c++20 -O2 "$m/oracle.cpp" -o "$work/oracle"
for c in cut29 cut36; do
    python3 "$m/pack.py" "$batch/$c" "$root/assets" "$work/$c"
    "$work/oracle" "$work/$c"
    "$work/ray-metal" "$work/out" "$batch/raster.metallib" "$work/$c"
done
