#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
if [[ $# -ne 5 ]]; then printf 'Usage: %s PREFIX METADATA SHADER_DIR REVISION SCRATCH_DIR\n' "$0" >&2; exit 2; fi
prefix=$1; metadata=$2; shader=$3; revision=$4; build=$5
mkdir -p "$build"
for item in raster.metallib metal-bindings.json; do test -f "$shader/$item" || { printf 'Missing %s/%s\n' "$shader" "$item" >&2; exit 1; }; done
libraryHash=$(shasum -a 256 "$shader/raster.metallib" | cut -d ' ' -f 1)
bindingHash=$(shasum -a 256 "$shader/metal-bindings.json" | cut -d ' ' -f 1)
python3 platform/mac-film-integration/make-scene-without-prototype-orchid.py "$build/scene-film.metal"
stages=(fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment)
objects=()
for stage in "${stages[@]}"; do
    source="platform/mac-taipei/generated/$stage.metal"
    if [[ "$stage" == scene ]]; then source="$build/scene-film.metal"; fi
    xcrun metal -c "$source" -o "$build/$stage.air"
    objects+=("$build/$stage.air")
done
xcrun metal -std=metal4.0 -c platform/mac-taipei/SirenCaustics.metal -o "$build/siren.air"
xcrun metal -std=metal4.0 -c platform/mac-taipei/RayProbe.metal -o "$build/ray.air"
xcrun metal -c platform/mac-film-ray-shadow/FilmRayShadow.metal -o "$build/mesh.air"
xcrun metal -std=metal4.0 -c platform/mac-shadow-mask/FilmShadowMask.metal -o "$build/shadow.air"
xcrun metal -c platform/mac-film-orbital/orbital.metal -o "$build/orbital.air"
xcrun metal -c platform/mac-film-dawn/DawnSky.metal -o "$build/dawn.air"
xcrun metal -c platform/mac-film-sanctuary/SanctuarySky.metal -o "$build/sanctuary.air"
xcrun metal -c platform/mac-film-shenzhen-sky/ShenzhenSky.metal -o "$build/shenzhen.air"
xcrun metal -c platform/mac-film-shanghai-sky/ShanghaiSky.metal -o "$build/shanghai.air"
xcrun metal -c platform/mac-film-particles/FilmParticles.metal -o "$build/particles.air"
xcrun metal -c platform/mac-film-rotor-wash/RotorWash.metal -o "$build/rotor.air"
xcrun metal -c platform/mac-film-codec/CodecKernels.metal -o "$build/codec.air"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen.air" "$build/shanghai.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/film.metallib"
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
for source in "$build/cues.cpp" "$build/support.cpp" src/core/json.cpp platform/mac-film-city/CityLayout.cpp platform/mac-film-city-cache/CityCache.cpp platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-original-city/CityPacking.cpp platform/mac-film-integration/FilmCamera.cpp platform/mac-film-integration/Progress.cpp \
    platform/mac-taipei/caustics.cpp platform/mac-taipei/post.cpp src/render/m1_scene.cpp src/render/city_modules.cpp src/render/bmesh.cpp src/render/btex.cpp src/core/baked_physics.cpp src/render/baked_cloth.cpp \
    src/audio/engine.cpp src/audio/audio_reactive.cpp src/inference/scripted_director.cpp platform/mac-film-director/FilmDirectorAdapter.cpp platform/mac-film-scene-constants/FilmSceneConstants.cpp platform/mac-film-live-controls/LiveControls.cpp platform/mac-film-live-scene/LiveScene.cpp; do
    xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Isrc/render -Iplatform/mac-taipei -c "$source" -o "$build/$(basename "${source%.cpp}").o"
done
for source in platform/mac-film-city-cache/MetalCityBuffers.mm platform/mac-film-city-cache/ExactCityController.mm platform/mac-film-original-graph/OriginalOpaqueRenderer.mm platform/mac-film-rotor-wash/RotorWashRenderer.mm platform/mac-film-particles/FilmParticleRenderer.mm platform/mac-film-mesh/FilmMeshRenderer.mm \
    platform/mac-film-ray-shadow/FilmRayShadowRenderer.mm platform/mac-shadow-mask/FilmShadowMask.mm platform/mac-film-codec/FilmCodec.mm platform/mac-film-codec/CodecMailbox.mm \
    platform/mac-film-director/Director.mm platform/mac-film-director/FilmDirectorPilot.mm platform/mac-film-live-scene/FilmLiveScene.mm platform/mac-film-shared-camera/FilmSharedCamera.mm; do
    xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -Iinclude -Isrc/core -c "$source" -o "$build/$(basename "${source%.mm}").o"
done
xcrun swiftc -O -import-objc-header platform/mac-film-integration/Bridging.h \
    platform/mac-film-comparison/source-capture/main.swift platform/mac-film-integration/FilmPipeline.swift platform/mac-film-tensor/FilmTensorCue.swift platform/mac-film-integration/FilmCodecView.swift platform/mac-taipei/RayProbe.swift \
    "$build/cues.o" "$build/support.o" "$build/json.o" "$build/RotorWashRenderer.o" "$build/FilmParticleRenderer.o" "$build/CityLayout.o" "$build/CityCache.o" "$build/MetalCityBuffers.o" "$build/ExactCityController.o" "$build/ScenePackets.o" "$build/CityPacking.o" "$build/OriginalOpaqueRenderer.o" "$build/FilmCamera.o" "$build/Progress.o" "$build/caustics.o" "$build/post.o" "$build/m1_scene.o" \
    "$build/city_modules.o" "$build/bmesh.o" "$build/btex.o" "$build/baked_physics.o" "$build/baked_cloth.o" "$build/FilmMeshRenderer.o" "$build/FilmRayShadowRenderer.o" "$build/FilmShadowMask.o" "$build/FilmCodec.o" "$build/CodecMailbox.o" "$build/engine.o" "$build/audio_reactive.o" "$build/FilmSceneConstants.o" "$build/LiveControls.o" "$build/LiveScene.o" "$build/FilmLiveScene.o" "$build/FilmSharedCamera.o" "$build/scripted_director.o" "$build/FilmDirectorAdapter.o" "$build/Director.o" "$build/FilmDirectorPilot.o" \
    -lc++ -framework CoreML -framework CoreMedia -framework CoreVideo -framework VideoToolbox -Xlinker -dead_strip -o "$build/capture"
filmHash=$(shasum -a 256 "$build/film.metallib" | cut -d ' ' -f 1)
env -u BOO_ORIGINAL_LIVE_SCENE -u BOO_TEST_ORIGINAL_OPAQUE_DIR BOO_ORIGINAL_OPAQUE_DIR="$shader" BOO_ORIGINAL_CITY_MOTION="${BOO_ORIGINAL_CITY_MOTION:-0}" BOO_ORIGINAL_FACADES="${BOO_ORIGINAL_FACADES:-0}" BOO_ORIGINAL_PRACTICAL_LIGHTS="${BOO_ORIGINAL_PRACTICAL_LIGHTS:-0}" BOO_ORIGINAL_WETNESS="${BOO_ORIGINAL_WETNESS:-1}" BOO_ORIGINAL_CITY_CACHE=0 BOO_ORIGINAL_CITY=1 BOO_ORIGINAL_GLASS=1 BOO_ORIGINAL_GLASS_EXTENDED=1 \
    "$build/capture" "$build/film.metallib" "$PWD/assets" "$prefix" "$metadata" "$shader" "$libraryHash" "$bindingHash" "$revision" "$filmHash"
[[ $(shasum -a 256 "$shader/raster.metallib" | cut -d ' ' -f 1) == "$libraryHash" && $(shasum -a 256 "$shader/metal-bindings.json" | cut -d ' ' -f 1) == "$bindingHash" ]] || { printf 'Shader artifacts changed during capture\n' >&2; exit 1; }
