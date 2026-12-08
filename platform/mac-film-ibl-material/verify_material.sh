#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-material.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -std=metal4.0 -c platform/mac-film-ibl-material/FilmMaterialInputs.metal -o "$build/material.air"
xcrun metallib "$build/material.air" -o "$build/material.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-film-ibl-material/verify_material.mm -framework Foundation -framework Metal -o "$build/verify"
"$build/verify" "$build/material.metallib"
