#!/bin/bash
# Rebuild from the DXC outputs produced by mac-film-shader-batch/compile.ps1.
# verify.py validates original source hashes, SPIR-V hashes, reflected ABI,
# Metal slot mapping, library link and its offscreen fixtures before success.
set -euo pipefail
cd "$(dirname "$0")/../.."
spirv="${1:?Usage: prepare-shaders.sh dxc-output-dir empty-build-dir}"
build="${2:?Usage: prepare-shaders.sh dxc-output-dir empty-build-dir}"
if [[ -e "$build" ]]; then echo "Build destination already exists: $build" >&2; exit 1; fi
mkdir -p "$build"
python3 platform/mac-film-shader-batch/verify.py "$spirv" "$build"
echo "Verified shader directory: $build"
