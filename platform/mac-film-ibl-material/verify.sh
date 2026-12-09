#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-ibl-terms.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -std=metal4.0 -fno-fast-math -c platform/mac-film-ibl-material/FilmDiffuseIbl.metal -o "$build/ibl.air"
xcrun metallib "$build/ibl.air" -o "$build/ibl.metallib"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-ibl-material/verify.mm src/render/btex.cpp -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/verify"
"$build/verify" assets/textures/pbr_ibl_env.btex "$build/ibl.metallib"
