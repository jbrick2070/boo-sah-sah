#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
raw=$(cd "${1:?raw output}" && pwd);mkdir -p "${2:?evidence output}";out=$(cd "$2" && pwd)
python3 platform/mac-film-quality-sweep/summarize.py "$raw" "$out"
xcrun swift platform/mac-film-quality-sweep/sheet.swift "$raw" "$out" "$PWD"
for img in "$out"/*-native.jpg "$out"/contact-*.jpg; do
    cwebp -quiet -q 84 -m 6 "$img" -o "${img%.jpg}.webp"
    test -s "${img%.jpg}.webp";unlink "$img"
done
