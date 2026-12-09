#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-sky-finish.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -std=metal4.0 -c platform/mac-film-material-finish/FilmSkyFinish.metal -o "$build/finish.air"
xcrun metallib "$build/finish.air" -o "$build/finish.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-film-material-finish/verify_sky_finish.mm -framework Foundation -framework Metal -o "$build/verify"
"$build/verify" "$build/finish.metallib"
