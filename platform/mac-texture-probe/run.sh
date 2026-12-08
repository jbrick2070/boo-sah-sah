#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-texture-probe.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -c platform/mac-texture-probe/probe.metal -o "$build/probe.air"
xcrun metallib "$build/probe.air" -o "$build/probe.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Wall -Wextra -Werror \
    platform/mac-texture-probe/probe.mm -framework Foundation -framework Metal \
    -framework IOSurface -o "$build/probe"
"$build/probe" "$build/probe.metallib"
