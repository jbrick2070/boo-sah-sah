#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-director.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun coremlcompiler compile platform/mac-director-probe/madame_n_director.mlmodel "$build" >/dev/null
xcrun clang++ -std=c++20 -O2 -fobjc-arc -DBOO_DIRECTOR_TESTING -Iinclude -Iplatform/mac-film-director \
    platform/mac-film-director/tests.mm platform/mac-film-director/Director.mm \
    src/inference/scripted_director.cpp -framework Foundation -framework CoreML \
    -o "$build/director-tests"
"$build/director-tests" "$build/madame_n_director.mlmodelc"
