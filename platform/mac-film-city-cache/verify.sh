#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/boo-city-cache.XXXXXX")
trap 'rm -rf "$work"' EXIT
python3 platform/mac-film-original-city/extract-instance.py --check
python3 platform/mac-film-city-cache/extract-certificate.py --check
python3 platform/mac-scene-evaluator/extract-source.py --check
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -pthread -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-city-cache/verify.cpp platform/mac-film-city-cache/CityCache.cpp \
    platform/mac-film-original-city/CityPacking.cpp platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp \
    src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp \
    -Wl,-dead_strip -o "$work/verify"
"$work/verify" assets
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -pthread -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-city-cache/verify-recent.cpp platform/mac-film-city-cache/RecentScheduler.cpp platform/mac-film-city-cache/SelectionCertificate.cpp platform/mac-film-city-cache/CityCache.cpp \
    platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp \
    src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp \
    -Wl,-dead_strip -o "$work/verify-recent"
"$work/verify-recent" assets
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -pthread -ffunction-sections -fdata-sections -Iinclude \
    platform/mac-film-city-cache/verify-certificate.cpp platform/mac-film-city-cache/SelectionCertificate.cpp platform/mac-film-city-cache/CityCache.cpp \
    platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-integration/Progress.cpp \
    src/render/bmesh.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp \
    -Wl,-dead_strip -o "$work/verify-certificate"
"$work/verify-certificate" assets
