#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
m=platform/mac-film-ray-overlay
w=$(mktemp -d "${TMPDIR:-/tmp}/boo-ray-overlay.XXXXXX")
trap 'find "$w" -maxdepth 1 -type f -delete; rmdir "$w"' EXIT
raster="${1:?original raster shader directory}";rays="${2:?original ray shader directory}"
# Test the exact existing graph renderer and its resources without modifying it.
python3 - "$w/Renderer.mm" <<'PY'
from pathlib import Path
import sys
src=Path('platform/mac-film-original-graph/OriginalOpaqueRenderer.mm').read_text()
i=src.rindex('@end')
Path(sys.argv[1]).write_text(src[:i]+'\n- (id<MTLBuffer>)testCounter {return _counter;}\n'+src[i:])
PY
xcrun clang++ -std=c++20 -DBOO_ORIGINAL_RAY_OVERLAY -fobjc-arc -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Iplatform/mac-film-original-graph -Wl,-dead_strip \
 "$m/verify.mm" "$m/FilmRayPass.mm" "$m/RayOverlay.mm" "$w/Renderer.mm" platform/mac-film-ray-atlas/RayAtlas.mm platform/mac-film-ray-coordinator/Coordinator.mm platform/mac-film-ray-vehicles/Vehicles.mm platform/mac-film-ray-parcel/Parcel.mm \
 platform/mac-film-shared-camera/FilmSharedCamera.mm platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-city/CityLayout.cpp platform/mac-film-original-city/CityPacking.cpp \
 platform/mac-film-city-cache/CityCache.cpp platform/mac-film-city-cache/MetalCityBuffers.mm platform/mac-film-city-cache/ExactCityController.mm platform/mac-film-integration/Progress.cpp \
 platform/mac-film-scene-constants/FilmSceneConstants.cpp src/audio/audio_reactive.cpp src/render/bmesh.cpp src/render/btex.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/core/baked_physics.cpp \
 -framework Metal -framework Foundation -o "$w/verify"
"$w/verify" "$raster" "$rays"
