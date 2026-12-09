#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
module=platform/mac-film-cloth
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-baked-cloth.XXXXXX")
trap 'find "$work" -depth -delete' EXIT
python3 "$module/extract-reference.py" "$work/source-reference.cpp"
xcrun metal -std=metal3.1 -c "$module/Probe.metal" -o "$work/probe.air"
xcrun metallib "$work/probe.air" -o "$work/probe.metallib"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Wl,-dead_strip \
    -Iinclude "$module/verify.cpp" "$work/source-reference.cpp" src/core/baked_physics.cpp platform/mac-film-integration/Progress.cpp \
    "$module/verify-metal.mm" src/render/baked_cloth.cpp src/render/bmesh.cpp src/render/city_modules.cpp \
    -framework Foundation -framework Metal -o "$work/verify"
MTL_DEBUG_LAYER=1 "$work/verify" "${1:-assets}" "$work/probe.metallib"
