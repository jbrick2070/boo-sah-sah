#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-street-finish.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -std=metal4.0 -fno-fast-math -c platform/mac-film-material-finish/FilmStreetFinish.metal -o "$build/street.air"
xcrun metallib "$build/street.air" -o "$build/street.metallib"
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc platform/mac-film-material-finish/verify_street_finish.mm -framework Foundation -framework Metal -o "$build/verify"
"$build/verify" "$build/street.metallib"
