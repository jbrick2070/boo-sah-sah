#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
b=$(mktemp -d "${TMPDIR:-/tmp}/boo-glass-targets.XXXXXX")
trap 'rm -rf "$b"' EXIT
xcrun clang++ -std=c++20 -O2 verify-bounds.cpp -o "$b/bounds"
"$b/bounds"
xcrun clang++ -std=c++20 -O2 -fobjc-arc verify-targets.mm -framework Foundation -framework Metal -o "$b/test"
"$b/test"
