#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-clean-graph.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/dumps"
app="$tmp/CleanGraph.app"
service="$app/Contents/XPCServices/org.boosahsah.cleangraph.receiver.xpc"
mkdir -p "$app/Contents/MacOS" "$service/Contents/MacOS"
cp platform/mac-clean-output/TestApp-Info.plist "$app/Contents/Info.plist"
cp platform/mac-clean-output/Receiver-Info.plist "$service/Contents/Info.plist"
stages=(fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment)
objects=()
python3 platform/mac-film-original-city/extract-instance.py --check
python3 platform/mac-film-integration/make-scene-without-prototype-orchid.py "$tmp/scene-film.metal"
for stage in "${stages[@]}"; do
    source="platform/mac-taipei/generated/$stage.metal"
    if [[ "$stage" == scene ]]; then source="$tmp/scene-film.metal"; fi
    xcrun metal -c "$source" -o "$tmp/$stage.air"
    objects+=("$tmp/$stage.air")
done
xcrun metal -std=metal4.0 -c platform/mac-taipei/SirenCaustics.metal -o "$tmp/siren.air"
xcrun metal -std=metal4.0 -c platform/mac-taipei/RayProbe.metal -o "$tmp/ray.air"
xcrun metal -c platform/mac-film-ray-shadow/FilmRayShadow.metal -o "$tmp/mesh.air"
xcrun metal -std=metal4.0 -c platform/mac-shadow-mask/FilmShadowMask.metal -o "$tmp/shadow.air"
xcrun metal -c platform/mac-film-orbital/orbital.metal -o "$tmp/orbital.air"
xcrun metal -c platform/mac-film-dawn/DawnSky.metal -o "$tmp/dawn.air"
xcrun metal -c platform/mac-film-sanctuary/SanctuarySky.metal -o "$tmp/sanctuary.air"
xcrun metal -c platform/mac-film-shenzhen-sky/ShenzhenSky.metal -o "$tmp/shenzhen-sky.air"
python3 platform/mac-film-shanghai-sky/generate_tables.py --check
xcrun metal -c platform/mac-film-shanghai-sky/ShanghaiSky.metal -o "$tmp/shanghai-sky.air"
xcrun metal -c platform/mac-film-particles/FilmParticles.metal -o "$tmp/particles.air"
xcrun metal -c platform/mac-film-rotor-wash/RotorWash.metal -o "$tmp/rotor.air"
xcrun metal -c platform/mac-film-codec/CodecKernels.metal -o "$tmp/codec.air"
xcrun metal -c platform/mac-clean-output/CleanTest.metal -o "$tmp/test.air"
xcrun metallib "${objects[@]}" "$tmp/siren.air" "$tmp/ray.air" "$tmp/mesh.air" "$tmp/shadow.air" "$tmp/orbital.air" "$tmp/dawn.air" "$tmp/sanctuary.air" "$tmp/shenzhen-sky.air" "$tmp/shanghai-sky.air" "$tmp/particles.air" "$tmp/rotor.air" "$tmp/codec.air" "$tmp/test.air" -o "$tmp/film.metallib"
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$tmp/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$tmp/support.cpp"
for source in "$tmp/cues.cpp" "$tmp/support.cpp" src/core/json.cpp platform/mac-film-city/CityLayout.cpp platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-original-city/CityPacking.cpp platform/mac-film-city-cache/CityCache.cpp platform/mac-film-integration/FilmCamera.cpp platform/mac-film-integration/Progress.cpp \
    platform/mac-taipei/caustics.cpp platform/mac-taipei/post.cpp src/render/m1_scene.cpp src/render/city_modules.cpp \
    src/render/bmesh.cpp src/render/btex.cpp src/core/baked_physics.cpp src/render/baked_cloth.cpp src/audio/audio_reactive.cpp platform/mac-film-scene-constants/FilmSceneConstants.cpp; do
    object="$tmp/$(basename "${source%.cpp}").o"
    xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Isrc/render -Iplatform/mac-taipei -c "$source" -o "$object"
done
for source in platform/mac-film-city-cache/MetalCityBuffers.mm platform/mac-film-city-cache/ExactCityController.mm platform/mac-film-shared-camera/FilmSharedCamera.mm platform/mac-film-original-graph/OriginalOpaqueRenderer.mm platform/mac-film-rotor-wash/RotorWashRenderer.mm platform/mac-film-codec/FilmCodec.mm platform/mac-film-codec/CodecMailbox.mm platform/mac-film-particles/FilmParticleRenderer.mm platform/mac-film-mesh/FilmMeshRenderer.mm platform/mac-film-ray-shadow/FilmRayShadowRenderer.mm platform/mac-shadow-mask/FilmShadowMask.mm platform/mac-clean-output/CleanFramePublisher.mm platform/mac-clean-output/PortAudit.mm; do
    object="$tmp/$(basename "${source%.mm}").o"
    if [[ "$source" == platform/mac-film-original-graph/OriginalOpaqueRenderer.mm || "$source" == platform/mac-film-city-cache/*.mm ]]; then
        xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -Iinclude -Isrc/core -c "$source" -o "$object"
    else
        xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -Isrc/core -c "$source" -o "$object"
    fi
done
xcrun clang++ -std=c++20 -O2 -fobjc-arc -DBOO_CLEAN_VERIFY platform/mac-clean-output/xpc_receiver.mm -framework Foundation -framework Metal -framework IOSurface -o "$service/Contents/MacOS/receiver"
xcrun swiftc -O -import-objc-header platform/mac-clean-output/Bridging.h \
    platform/mac-clean-output/main.swift platform/mac-film-integration/FilmPipeline.swift platform/mac-film-tensor/FilmTensorCue.swift platform/mac-film-integration/FilmCodecView.swift platform/mac-taipei/RayProbe.swift \
    "$tmp/cues.o" "$tmp/support.o" "$tmp/json.o" "$tmp/RotorWashRenderer.o" "$tmp/FilmParticleRenderer.o" "$tmp/CityLayout.o" "$tmp/ScenePackets.o" "$tmp/CityPacking.o" "$tmp/CityCache.o" "$tmp/MetalCityBuffers.o" "$tmp/ExactCityController.o" "$tmp/OriginalOpaqueRenderer.o" "$tmp/FilmSharedCamera.o" "$tmp/FilmSceneConstants.o" "$tmp/audio_reactive.o" "$tmp/FilmCamera.o" "$tmp/Progress.o" "$tmp/caustics.o" "$tmp/post.o" "$tmp/m1_scene.o" \
    "$tmp/city_modules.o" "$tmp/bmesh.o" "$tmp/btex.o" "$tmp/baked_physics.o" "$tmp/baked_cloth.o" "$tmp/FilmMeshRenderer.o" "$tmp/FilmRayShadowRenderer.o" "$tmp/FilmShadowMask.o" "$tmp/FilmCodec.o" "$tmp/CodecMailbox.o" "$tmp/CleanFramePublisher.o" "$tmp/PortAudit.o" \
    -lc++ -framework CoreMedia -framework CoreVideo -framework VideoToolbox -framework IOSurface -Xlinker -dead_strip -o "$app/Contents/MacOS/verify"
codesign --force --sign - --timestamp=none "$service"
codesign --force --sign - --timestamp=none "$app"
"$app/Contents/MacOS/verify" "$tmp/film.metallib" "$PWD/assets" "$tmp/dumps"
