#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-startup-gate.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun swiftc -O platform/mac-film-startup/StartupGate.swift platform/mac-film-startup/verify.swift -o "$build/test"
"$build/test"
python3 platform/mac-film-startup/test_probe.py
python3 platform/mac-film-startup/test_gate.py
python3 platform/mac-film-startup/probe.py
