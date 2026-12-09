#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
output=${1:-"${TMPDIR:-/tmp}/boo-film-integration.png"}
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-integration.XXXXXX")
trap 'rm -rf "$build"' EXIT
stages=(fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment)
objects=()
python3 platform/mac-film-original-city/extract-instance.py --check
python3 platform/mac-film-integration/make-scene-without-prototype-orchid.py "$build/scene-film.metal"
for stage in "${stages[@]}"; do
    source="platform/mac-taipei/generated/$stage.metal"
    if [[ "$stage" == scene ]]; then source="$build/scene-film.metal"; fi
    xcrun metal -c "$source" -o "$build/$stage.air"
    objects+=("$build/$stage.air")
done
xcrun metal -c platform/mac-taipei/generated/scene.metal -o "$build/scene-prototype.air"
xcrun metal -std=metal4.0 -c platform/mac-taipei/SirenCaustics.metal -o "$build/siren.air"
xcrun metal -std=metal4.0 -c platform/mac-taipei/RayProbe.metal -o "$build/ray.air"
xcrun metal -c platform/mac-film-ray-shadow/FilmRayShadow.metal -o "$build/mesh.air"
xcrun metal -std=metal4.0 -c platform/mac-shadow-mask/FilmShadowMask.metal -o "$build/shadow.air"
xcrun metal -c platform/mac-film-orbital/orbital.metal -o "$build/orbital.air"
xcrun metal -c platform/mac-film-dawn/DawnSky.metal -o "$build/dawn.air"
python3 platform/mac-film-sanctuary/generate_tables.py --check
xcrun metal -c platform/mac-film-sanctuary/SanctuarySky.metal -o "$build/sanctuary.air"
python3 platform/mac-film-shenzhen-sky/generate_tables.py --check
xcrun metal -c platform/mac-film-shenzhen-sky/ShenzhenSky.metal -o "$build/shenzhen-sky.air"
python3 platform/mac-film-shanghai-sky/generate_tables.py --check
xcrun metal -c platform/mac-film-shanghai-sky/ShanghaiSky.metal -o "$build/shanghai-sky.air"
xcrun metal -c platform/mac-film-particles/FilmParticles.metal -o "$build/particles.air"
xcrun metal -c platform/mac-film-rotor-wash/RotorWash.metal -o "$build/rotor.air"
xcrun metal -c platform/mac-film-codec/CodecKernels.metal -o "$build/codec.air"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/codec.air" -o "$build/no-rotor.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/no-sanctuary.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/film.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/no-shanghai.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/no-shenzhen.metallib"
original_objects=()
for stage in "${stages[@]}"; do
    if [[ "$stage" == scene ]]; then original_objects+=("$build/scene-prototype.air"); else original_objects+=("$build/$stage.air"); fi
done
xcrun metallib "${original_objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/prototype-scene.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/no-shadow.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/rotor.air" "$build/codec.air" -o "$build/no-particles.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-film-dawn/verify.mm -framework Foundation -framework Metal -o "$build/verify-dawn"
"$build/verify-dawn" "$build/film.metallib"
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
xcrun coremlcompiler compile platform/mac-director-probe/madame_n_director.mlmodel "$build" >/dev/null
for source in "$build/cues.cpp" "$build/support.cpp" src/core/json.cpp platform/mac-film-city/CityLayout.cpp platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-original-city/CityPacking.cpp platform/mac-film-city-cache/CityCache.cpp platform/mac-film-integration/FilmCamera.cpp platform/mac-film-integration/Progress.cpp \
    platform/mac-taipei/caustics.cpp platform/mac-taipei/post.cpp src/render/m1_scene.cpp src/render/city_modules.cpp \
    src/render/bmesh.cpp src/render/btex.cpp src/core/baked_physics.cpp src/render/baked_cloth.cpp src/audio/engine.cpp src/audio/audio_reactive.cpp src/inference/scripted_director.cpp platform/mac-film-director/FilmDirectorAdapter.cpp platform/mac-film-scene-constants/FilmSceneConstants.cpp platform/mac-film-live-controls/LiveControls.cpp platform/mac-film-live-scene/LiveScene.cpp; do
    object="$build/$(basename "${source%.cpp}").o"
    xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Isrc/render -Iplatform/mac-taipei -c "$source" -o "$object"
done
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude platform/mac-film-sanctuary/verify.mm "$build/m1_scene.o" "$build/city_modules.o" -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/verify-sanctuary"
"$build/verify-sanctuary" "$build/film.metallib"
source platform/mac-film-ray-overlay/optional-build.sh
xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc ${ray_cpp_flags[@]+"${ray_cpp_flags[@]}"} -Iinclude -c platform/mac-film-original-graph/OriginalOpaqueRenderer.mm -o "$build/OriginalOpaqueRenderer.o"
for source in platform/mac-film-city-cache/MetalCityBuffers.mm platform/mac-film-city-cache/ExactCityController.mm; do
    xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -Iinclude -c "$source" -o "$build/$(basename "${source%.mm}").o"
done
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -Isrc/core -c platform/mac-film-rotor-wash/RotorWashRenderer.mm -o "$build/RotorWashRenderer.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -Isrc/core -c platform/mac-film-particles/FilmParticleRenderer.mm -o "$build/FilmParticleRenderer.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-film-mesh/FilmMeshRenderer.mm -o "$build/FilmMeshRenderer.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-film-ray-shadow/FilmRayShadowRenderer.mm -o "$build/FilmRayShadowRenderer.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-shadow-mask/FilmShadowMask.mm -o "$build/FilmShadowMask.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -c platform/mac-film-codec/FilmCodec.mm -o "$build/FilmCodec.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -c platform/mac-film-codec/CodecMailbox.mm -o "$build/CodecMailbox.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-film-director/Director.mm -o "$build/Director.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-film-director/FilmDirectorPilot.mm -o "$build/FilmDirectorPilot.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-film-live-scene/FilmLiveScene.mm -o "$build/FilmLiveScene.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-film-shared-camera/FilmSharedCamera.mm -o "$build/FilmSharedCamera.o"
integration_entry=platform/mac-film-integration/main.swift
if [[ "${BOO_TEST_ORIGINAL_RAYS:-0}" == 1 ]]; then
    [[ "${BOO_BUILD_ORIGINAL_RAYS:-0}" == 1 ]] || { echo 'Ray graph verification requires BOO_BUILD_ORIGINAL_RAYS=1' >&2; exit 2; }
    integration_entry=platform/mac-film-ray-overlay/graph-test/main.swift
    if [[ "${BOO_TEST_QUALITY_SWEEP:-0}" == 1 ]]; then integration_entry=platform/mac-film-quality-sweep/main.swift; fi
    if [[ "${BOO_TEST_MOVING_RAY_GRAPH:-0}" == 1 ]]; then integration_entry=platform/mac-film-ray-current/main.swift; fi
    if [[ "${BOO_TEST_ORIGINAL_RAY_RESOLVE:-0}" == 1 ]]; then integration_entry=platform/mac-film-ray-resolve/graph-test/main.swift; fi
fi
xcrun swiftc -O ${ray_swift_flags[@]+"${ray_swift_flags[@]}"} ${ray_objects[@]+"${ray_objects[@]}"} -import-objc-header platform/mac-film-integration/Bridging.h \
    "$integration_entry" platform/mac-film-integration/FilmPipeline.swift platform/mac-film-tensor/FilmTensorCue.swift platform/mac-film-integration/FilmCodecView.swift platform/mac-film-integration/VerifyFilmCodec.swift platform/mac-taipei/RayProbe.swift \
    "$build/cues.o" "$build/support.o" "$build/json.o" "$build/RotorWashRenderer.o" "$build/FilmParticleRenderer.o" "$build/CityLayout.o" "$build/ScenePackets.o" "$build/CityPacking.o" "$build/CityCache.o" "$build/MetalCityBuffers.o" "$build/ExactCityController.o" "$build/OriginalOpaqueRenderer.o" "$build/FilmCamera.o" "$build/Progress.o" "$build/caustics.o" "$build/post.o" "$build/m1_scene.o" \
    "$build/city_modules.o" "$build/bmesh.o" "$build/btex.o" "$build/baked_physics.o" "$build/baked_cloth.o" "$build/FilmMeshRenderer.o" "$build/FilmRayShadowRenderer.o" "$build/FilmShadowMask.o" "$build/FilmCodec.o" "$build/CodecMailbox.o" "$build/engine.o" "$build/audio_reactive.o" "$build/FilmSceneConstants.o" "$build/LiveControls.o" "$build/LiveScene.o" "$build/FilmLiveScene.o" "$build/FilmSharedCamera.o" "$build/scripted_director.o" "$build/FilmDirectorAdapter.o" "$build/Director.o" "$build/FilmDirectorPilot.o" \
    -lc++ -framework CoreML -framework CoreMedia -framework CoreVideo -framework VideoToolbox -Xlinker -dead_strip -o "$build/verify"
if [[ "${BOO_TEST_ORIGINAL_RAYS:-0}" == 1 ]]; then
    BOO_DIRECTOR_MODEL="$build/madame_n_director.mlmodelc" "$build/verify" "$build/film.metallib" assets
    exit
fi
if [[ "${BOO_TEST_BAKED_CLOTH:-0}" == 1 ]]; then
    "$build/verify" "$build/film.metallib" assets "$build/unused.png" --verify-baked-cloth
    exit
fi
BOO_DIRECTOR_MODEL="$build/madame_n_director.mlmodelc" BOO_ORCHID_REFERENCE_LIBRARY="$build/prototype-scene.metallib" "$build/verify" "$build/film.metallib" assets "$output"
if [[ -n "${BOO_TEST_ORIGINAL_LIVE_DIR:-}" ]]; then
    BOO_ORIGINAL_OPAQUE_DIR="$BOO_TEST_ORIGINAL_LIVE_DIR" BOO_DIRECTOR_MODEL="$build/madame_n_director.mlmodelc" "$build/verify" "$build/film.metallib" assets "$build/unused.png" --verify-original-live
fi
if [[ -n "${BOO_TEST_CITY_MOTION_DIR:-}" ]]; then
    BOO_ORIGINAL_OPAQUE_DIR="$BOO_TEST_CITY_MOTION_DIR" "$build/verify" "$build/film.metallib" assets "$build/unused.png" --verify-original-city-motion
fi
if [[ -n "${BOO_TEST_ORIGINAL_FACADE_DIR:-}" ]]; then
    BOO_ORIGINAL_OPAQUE_DIR="$BOO_TEST_ORIGINAL_FACADE_DIR" "$build/verify" "$build/film.metallib" assets "$build/unused.png" --verify-original-facades
fi
if [[ -n "${BOO_TEST_ORIGINAL_CITY_DIR:-}" ]]; then
    BOO_ORIGINAL_OPAQUE_DIR="$BOO_TEST_ORIGINAL_CITY_DIR" "$build/verify" "$build/film.metallib" assets "$build/unused.png" --verify-original-city
fi
if [[ -n "${BOO_TEST_EXTENDED_GLASS_DIR:-}" ]]; then
    BOO_ORIGINAL_OPAQUE_DIR="$BOO_TEST_EXTENDED_GLASS_DIR" "$build/verify" "$build/film.metallib" assets "$build/unused.png" --verify-extended-glass
    exit 0
fi
if [[ -n "${BOO_TEST_ORIGINAL_GLASS_DIR:-}" ]]; then
    BOO_ORIGINAL_OPAQUE_DIR="$BOO_TEST_ORIGINAL_GLASS_DIR" "$build/verify" "$build/film.metallib" assets "$build/unused.png" --verify-original-glass
    exit 0
fi
if [[ -n "${BOO_TEST_ORIGINAL_OPAQUE_DIR:-}" ]]; then
    BOO_ORIGINAL_OPAQUE_DIR="$BOO_TEST_ORIGINAL_OPAQUE_DIR" "$build/verify" "$build/film.metallib" assets "$build/unused.png" --verify-original-graph
fi
"$build/verify" "$build/no-shadow.metallib" assets "$build/fallback.png" --verify-shadow-fallback
"$build/verify" "$build/no-particles.metallib" assets "$build/no-particles.png" --verify-particle-fallback
"$build/verify" "$build/no-rotor.metallib" assets "$build/no-rotor.png" --verify-rotor-fallback
"$build/verify" "$build/no-sanctuary.metallib" assets "$build/no-sanctuary.png" --verify-sanctuary-fallback
"$build/verify" "$build/no-shenzhen.metallib" assets "$build/no-shenzhen.png" --verify-shenzhen-fallback
"$build/verify" "$build/no-shanghai.metallib" assets "$build/no-shanghai.png" --verify-shanghai-fallback

mkdir -p "$build/fallback-assets/textures"
ln -s "$PWD/assets/meshes" "$build/fallback-assets/meshes"
ln -s "$PWD/assets/physics" "$build/fallback-assets/physics"
ln -s "$PWD/assets/cues" "$build/fallback-assets/cues"
for texture in pbr_albedo_alpha.btex pbr_normal.btex pbr_ormt.btex; do
    ln -s "$PWD/assets/textures/$texture" "$build/fallback-assets/textures/$texture"
done
"$build/verify" "$build/film.metallib" "$build/fallback-assets" "$build/env-fallback.png" --verify-environment-fallback
mkdir -p "$build/no-cues-assets"
for folder in meshes physics textures; do
    ln -s "$PWD/assets/$folder" "$build/no-cues-assets/$folder"
done
"$build/verify" "$build/film.metallib" "$build/no-cues-assets" "$build/no-cues.png" --verify-particle-fallback
