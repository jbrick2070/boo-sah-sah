#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-sky-terms.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -std=metal4.0 -c platform/mac-film-ibl-material/FilmSky.metal -o "$build/sky.air"
xcrun metallib "$build/sky.air" -o "$build/sky.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-film-ibl-material/verify_sky.mm -framework Foundation -framework Metal -o "$build/verify"
"$build/verify" assets/shaders/m2_mesh.hlsl "$build/sky.metallib"
