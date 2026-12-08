#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-particles.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun metal -c platform/mac-particle-probe/particles.metal -o "$build/particles.air"
xcrun metallib "$build/particles.air" -o "$build/particles.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Wall -Wextra -Werror -Isrc/core \
    platform/mac-particle-probe/probe.mm -framework Foundation -framework Metal -o "$build/probe"
"$build/probe" "$build/particles.metallib"
