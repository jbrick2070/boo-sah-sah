#!/bin/bash
# The only PC transfer is through the direct, bound Ethernet route in the helpers.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-post-all.XXXXXX")
trap 'rm -rf "$work"' EXIT
TMPDIR="$work/" bash platform/mac-film-post-batch/compile-wired.sh | tee "$work/compile.log"
artifacts=$(sed -n 's/^Post shader artifacts: //p' "$work/compile.log")
[[ -n "$artifacts" && -f "$artifacts/build/post.metallib" ]] || { echo 'Translated build missing' >&2; exit 1; }
TMPDIR="$work/" bash platform/mac-film-post-batch/run-wired.sh "$artifacts/build"
TMPDIR="$work/" bash platform/mac-film-post-batch/compare-preview.sh "$artifacts/build"
printf '%s\n' 'PASS post shader wired and prototype comparisons'
