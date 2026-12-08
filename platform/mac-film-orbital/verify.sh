#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
output=${1:-"${TMPDIR:-/tmp}/boo-orbital.png"}
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-orbital-verify.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -c platform/mac-taipei/generated/fullscreen.metal -o "$build/fullscreen.air"
xcrun metal -c platform/mac-film-orbital/orbital.metal -o "$build/orbital.air"
xcrun metallib "$build/fullscreen.air" "$build/orbital.air" -o "$build/orbital.metallib"
xcrun swiftc -O platform/mac-film-orbital/verify.swift -o "$build/verify"
"$build/verify" "$build/orbital.metallib" "$output"
