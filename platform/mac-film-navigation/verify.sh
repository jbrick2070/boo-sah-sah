#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-navigation.XXXXXX")
trap 'rm -rf "$build"' EXIT
xcrun swiftc -O platform/mac-film-navigation/FilmNavigation.swift platform/mac-film-navigation/verify.swift -o "$build/verify"
"$build/verify" assets/cues/film_360s.json
