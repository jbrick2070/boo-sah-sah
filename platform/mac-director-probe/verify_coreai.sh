#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${COREML_PYTHON:?Set COREML_PYTHON to a Python with requirements.txt installed}"
: "${COREAI_PYTHON:?Set COREAI_PYTHON to Python 3.11+ with coreai-core 1.0.0 installed}"
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-coreai-director.XXXXXX")
trap 'rm -rf "$build"' EXIT
"$COREML_PYTHON" platform/mac-director-probe/make_holdout.py "$build/input.f32" "$build/expected.f32"
"$COREAI_PYTHON" platform/mac-director-probe/coreai_author_experiment.py "$build/director.aimodel"
xcrun swiftc -O -parse-as-library platform/mac-director-probe/coreai_runtime_probe.swift -o "$build/probe"
for units in cpu ane; do
    "$build/probe" "$build/director.aimodel" "$build/input.f32" "$build/$units.f32" "$units"
    "$COREML_PYTHON" platform/mac-director-probe/compare_holdout.py "$build/expected.f32" "$build/$units.f32"
done
