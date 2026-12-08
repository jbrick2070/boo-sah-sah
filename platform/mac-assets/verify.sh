#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build="$(mktemp -d "${TMPDIR:-/tmp}/boo-sah-sah-mac-assets.XXXXXX")"
trap 'rm -rf "$build"' EXIT
xcrun metal -c platform/mac-assets/verify.metal -o "$build/verify.air"
xcrun metallib "$build/verify.air" -o "$build/verify.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude \
    platform/mac-assets/verify.mm src/render/bmesh.cpp src/render/btex.cpp \
    -framework Foundation -framework Metal -o "$build/verify-assets"
"$build/verify-assets" "$PWD" "$build/verify.metallib"
