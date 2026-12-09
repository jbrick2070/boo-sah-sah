#!/bin/bash
set -euo pipefail
ray=$(cd "${1:?original ray build}" && pwd);raster=$(cd "${2:?original raster build}" && pwd)
cd "$(dirname "$0")/../.."
BOO_ORIGINAL_CITY=1 BOO_ORIGINAL_CITY_RAYS=1 BOO_ORIGINAL_CITY_MOTION=1 BOO_ORIGINAL_FACADES=1 BOO_ORIGINAL_GLASS=1 BOO_ORIGINAL_GLASS_EXTENDED=1 \
BOO_BUILD_ORIGINAL_RAYS=1 BOO_TEST_ORIGINAL_RAYS=1 BOO_TEST_MOVING_RAY_GRAPH=1 BOO_ORIGINAL_RAY_DIR="$ray" BOO_ORIGINAL_OPAQUE_DIR="$raster" BOO_ALLOW_PARTIAL_RAY_SCENE=1 BOO_ORIGINAL_PATH_LEVEL=3 bash platform/mac-film-integration/verify.sh
