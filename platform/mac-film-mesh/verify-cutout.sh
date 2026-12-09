#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-cutout-check.XXXXXX")
trap 'find "$build" -depth -delete' EXIT
xcrun metal -c platform/mac-shadow-material-probe/DirectAmbient.metal -o "$build/mesh.air"
xcrun metallib "$build/mesh.air" -o "$build/mesh.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-film-mesh/verify-cutout.mm \
    -framework Foundation -framework Metal -o "$build/check"
"$build/check" "$build/mesh.metallib"
