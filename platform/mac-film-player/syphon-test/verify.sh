#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
app=${BOO_SYPHON_APP:?Set BOO_SYPHON_APP to a player app built by platform/mac-film-player/build.sh}
frameworks="$app/Contents/Frameworks"
[[ -d "$frameworks/Syphon.framework" ]]
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-syphon-lifecycle.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
xcrun clang++ -std=c++20 -O2 -fobjc-arc -F"$frameworks" -c platform/mac-syphon-graph/Publisher.mm -o "$tmp/Publisher.o"
xcrun swiftc -O -import-objc-header platform/mac-syphon-graph/Publisher.h \
    platform/mac-film-player/syphon-test/main.swift platform/mac-film-player/SyphonOutput.swift "$tmp/Publisher.o" \
    -lc++ -F"$frameworks" -framework Syphon -framework Metal -Xlinker -rpath -Xlinker "$frameworks" -o "$tmp/test"
"$tmp/test"
