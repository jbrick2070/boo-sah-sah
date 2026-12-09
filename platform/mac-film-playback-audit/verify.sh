#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-playback-audit-check.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 platform/mac-film-playback-audit/test_analysis.py
python3 platform/mac-film-playback-audit/test_runner.py
xcrun swiftc platform/mac-film-playback-audit/Scenario.swift platform/mac-film-playback-audit/test_scenario.swift -o "$work/test-scenario"
"$work/test-scenario"
python3 platform/mac-film-playback-audit/generate.py "$work/main.swift"
printf '%s\n' 'PASS audit checks; no player was launched'
