#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
exec python3 -I shader-cache.py --fetch "$@"
