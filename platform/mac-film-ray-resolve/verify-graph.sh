#!/bin/bash
# Select the isolated split graph entry in the regular integration build.
set -euo pipefail
if [[ $# != 3 ]]; then echo "Usage: $0 <ray dir> <raster dir> <history build dir>" >&2; exit 2; fi
BOO_ORIGINAL_RAY_DIR=$(cd "$1" && pwd); BOO_ORIGINAL_OPAQUE_DIR=$(cd "$2" && pwd); BOO_ORIGINAL_RAY_RESOLVE_DIR=$(cd "$3" && pwd)
export BOO_ORIGINAL_RAY_DIR BOO_ORIGINAL_OPAQUE_DIR BOO_ORIGINAL_RAY_RESOLVE_DIR
export BOO_BUILD_ORIGINAL_RAYS=1 BOO_TEST_ORIGINAL_RAYS=1 BOO_TEST_ORIGINAL_RAY_RESOLVE=1 BOO_ORIGINAL_PATH_LEVEL=3 BOO_ALLOW_PARTIAL_RAY_SCENE=1
cd "$(dirname "$0")/../.."
bash platform/mac-film-integration/verify.sh
