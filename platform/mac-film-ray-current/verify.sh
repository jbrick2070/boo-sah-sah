#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
BOO_TEST_CURRENT_TLAS=1 bash platform/mac-film-ray-coordinator/verify.sh "${1:?validated source ray build with CSAmbient}"
