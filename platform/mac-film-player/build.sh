#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-player.XXXXXX")
trap 'rm -r "$build"' EXIT
app="${FILM_PLAYER_APP:-$root/platform/mac-film-player/.build/Boo Sah Sah Experimental.app}"
resources="$app/Contents/Resources"
mkdir -p "$resources" "$app/Contents/MacOS"
# Reuse the pinned framework cache when available, including during offline builds.
# The cache is small, local, and never installed in a system framework directory.
commit=f4761677a45b8034a3c2069ec0f3d2553da81fba
cache_root="${BOO_SYPHON_CACHE_DIR:-$HOME/Library/Caches/org.boosahsah.mac-film/Syphon}"
cache="$cache_root/$commit"
if [[ -d "$cache/Syphon.framework" && -f "$cache/License.txt" && -f "$cache/revision" && $(<"$cache/revision") == "$commit" ]]; then
    frameworks="$cache"; syphon_license="$cache/License.txt"
else
    git init -q "$build/syphon"
    git -C "$build/syphon" remote add origin https://github.com/Syphon/Syphon-Framework.git
    GIT_TERMINAL_PROMPT=0 git -C "$build/syphon" fetch -q --depth=1 origin "$commit"
    git -C "$build/syphon" checkout -q --detach FETCH_HEAD
    [[ $(git -C "$build/syphon" rev-parse HEAD) == "$commit" ]]
    xcodebuild -quiet -project "$build/syphon/Syphon.xcodeproj" -scheme Syphon -configuration Release \
        -derivedDataPath "$build/syphon-build" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build >"$build/syphon.log" 2>&1 || {
        cat "$build/syphon.log" >&2; exit 1;
    }
    frameworks="$build/syphon-build/Build/Products/Release"; syphon_license="$build/syphon/License.txt"
    if mkdir -p "$cache_root"; then
        (
            if mkdir "$cache.lock" 2>/dev/null; then
                stage=''
                trap 'if [[ -n "$stage" && -d "$stage" ]]; then rm -r "$stage"; fi; rmdir "$cache.lock" 2>/dev/null || true' EXIT
                if [[ ! -e "$cache" ]]; then
                    stage=$(mktemp -d "$cache_root/.syphon.XXXXXX") || exit 1
                    ditto "$frameworks/Syphon.framework" "$stage/Syphon.framework" &&
                        cp "$syphon_license" "$stage/License.txt" &&
                        printf '%s\n' "$commit" > "$stage/revision" &&
                        mv "$stage" "$cache" || exit 1
                fi
            fi
        ) || printf 'Could not save the Syphon build cache; this build can still proceed.\n' >&2
    fi
fi
mkdir -p "$app/Contents/Frameworks"
ditto "$frameworks/Syphon.framework" "$app/Contents/Frameworks/Syphon.framework"
cp "$syphon_license" "$resources/Syphon-License.txt"
xcrun coremlcompiler compile platform/mac-director-probe/madame_n_director.mlmodel "$build" >/dev/null
ditto "$build/madame_n_director.mlmodelc" "$resources/madame_n_director.mlmodelc"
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
xcrun metal -std=metal4.0 -c platform/mac-taipei/SirenCaustics.metal -o "$build/siren.air"
xcrun metal -std=metal4.0 -c platform/mac-taipei/RayProbe.metal -o "$build/ray.air"
xcrun metal -c platform/mac-film-ray-shadow/FilmRayShadow.metal -o "$build/mesh.air"
xcrun metal -std=metal4.0 -c platform/mac-shadow-mask/FilmShadowMask.metal -o "$build/shadow.air"
xcrun metal -c platform/mac-film-orbital/orbital.metal -o "$build/orbital.air"
xcrun metal -c platform/mac-film-dawn/DawnSky.metal -o "$build/dawn.air"
xcrun metal -c platform/mac-film-sanctuary/SanctuarySky.metal -o "$build/sanctuary.air"
xcrun metal -c platform/mac-film-shenzhen-sky/ShenzhenSky.metal -o "$build/shenzhen-sky.air"
python3 platform/mac-film-shanghai-sky/generate_tables.py --check
xcrun metal -c platform/mac-film-shanghai-sky/ShanghaiSky.metal -o "$build/shanghai-sky.air"
xcrun metal -c platform/mac-film-particles/FilmParticles.metal -o "$build/particles.air"
xcrun metal -c platform/mac-film-rotor-wash/RotorWash.metal -o "$build/rotor.air"
xcrun metal -c platform/mac-film-codec/CodecKernels.metal -o "$build/codec.air"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$resources/film.metallib"
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
for source in "$build/cues.cpp" "$build/support.cpp" src/core/json.cpp platform/mac-film-captions/FilmCaptions.cpp platform/mac-film-city/CityLayout.cpp platform/mac-scene-evaluator/ScenePackets.cpp platform/mac-film-original-city/CityPacking.cpp platform/mac-film-city-cache/CityCache.cpp platform/mac-film-integration/FilmCamera.cpp platform/mac-film-integration/Progress.cpp \
    platform/mac-taipei/caustics.cpp platform/mac-taipei/post.cpp src/render/m1_scene.cpp src/render/city_modules.cpp \
    src/render/bmesh.cpp src/render/btex.cpp src/core/baked_physics.cpp src/render/baked_cloth.cpp src/audio/engine.cpp src/audio/audio_reactive.cpp src/inference/scripted_director.cpp platform/mac-film-director/FilmDirectorAdapter.cpp platform/mac-film-scene-constants/FilmSceneConstants.cpp platform/mac-film-live-controls/LiveControls.cpp platform/mac-film-live-scene/LiveScene.cpp; do
    object="$build/$(basename "${source%.cpp}").o"
    xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Isrc/render -Iplatform/mac-taipei -c "$source" -o "$object"
done
source platform/mac-film-ray-overlay/optional-build.sh
ray_player_sources=()
if [[ "${BOO_BUILD_ORIGINAL_RAYS:-0}" == 1 ]]; then
    ray_player_sources=(platform/mac-film-ray-player/RayPlayerStatus.swift platform/mac-film-ray-player/RayBundleCheck.swift)
fi
for source in platform/mac-film-city-cache/MetalCityBuffers.mm platform/mac-film-city-cache/ExactCityController.mm platform/mac-film-original-graph/OriginalOpaqueRenderer.mm platform/mac-film-rotor-wash/RotorWashRenderer.mm platform/mac-film-codec/FilmCodec.mm platform/mac-film-codec/CodecMailbox.mm platform/mac-film-particles/FilmParticleRenderer.mm platform/mac-film-mesh/FilmMeshRenderer.mm platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-audio/FilmAudioCoordinator.mm platform/mac-film-custom-audio/StreamDecoder.mm platform/mac-film-custom-audio/CustomAudioHandoff.mm \
    platform/mac-film-ray-shadow/FilmRayShadowRenderer.mm platform/mac-shadow-mask/FilmShadowMask.mm platform/mac-film-director/Director.mm platform/mac-film-director/FilmDirectorPilot.mm platform/mac-film-live-scene/FilmLiveScene.mm platform/mac-film-shared-camera/FilmSharedCamera.mm; do
    object="$build/$(basename "${source%.mm}").o"
    if [[ "$source" == platform/mac-film-original-graph/OriginalOpaqueRenderer.mm || "$source" == platform/mac-film-city-cache/*.mm ]]; then
        xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc ${ray_cpp_flags[@]+"${ray_cpp_flags[@]}"} -Iinclude -Isrc/core -c "$source" -o "$object"
    else
        xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -Isrc/core -c "$source" -o "$object"
    fi
done
xcrun clang++ -std=c++20 -O2 -fobjc-arc -F"$frameworks" -c platform/mac-syphon-graph/Publisher.mm -o "$build/Publisher.o"
xcrun swiftc -O ${ray_swift_flags[@]+"${ray_swift_flags[@]}"} -import-objc-header platform/mac-film-player/Bridging.h \
    ${ray_player_sources[@]+"${ray_player_sources[@]}"} ${ray_objects[@]+"${ray_objects[@]}"} \
    platform/mac-film-player/main.swift platform/mac-film-startup/StartupGate.swift platform/mac-film-navigation/FilmNavigation.swift platform/mac-film-player/SyphonOutput.swift platform/mac-film-integration/FilmPipeline.swift platform/mac-film-tensor/FilmTensorCue.swift platform/mac-film-integration/FilmCodecView.swift platform/mac-taipei/RayProbe.swift \
    "$build/cues.o" "$build/support.o" "$build/json.o" "$build/FilmCaptions.o" "$build/RotorWashRenderer.o" "$build/FilmParticleRenderer.o" "$build/CityLayout.o" "$build/ScenePackets.o" "$build/CityPacking.o" "$build/CityCache.o" "$build/MetalCityBuffers.o" "$build/ExactCityController.o" "$build/OriginalOpaqueRenderer.o" "$build/FilmCamera.o" "$build/Progress.o" "$build/caustics.o" "$build/post.o" "$build/m1_scene.o" \
    "$build/city_modules.o" "$build/bmesh.o" "$build/btex.o" "$build/baked_physics.o" "$build/baked_cloth.o" "$build/engine.o" "$build/audio_reactive.o" "$build/FilmSceneConstants.o" "$build/LiveControls.o" "$build/LiveScene.o" "$build/FilmLiveScene.o" "$build/FilmSharedCamera.o" "$build/FilmMeshRenderer.o" "$build/ManualSoundtrack.o" "$build/FilmAudioCoordinator.o" "$build/StreamDecoder.o" "$build/CustomAudioHandoff.o" "$build/FilmRayShadowRenderer.o" "$build/FilmShadowMask.o" "$build/FilmCodec.o" "$build/CodecMailbox.o" "$build/Publisher.o" "$build/scripted_director.o" "$build/FilmDirectorAdapter.o" "$build/Director.o" "$build/FilmDirectorPilot.o" \
    -lc++ -F"$frameworks" -framework Syphon -framework CoreML -framework AVFoundation -framework AudioToolbox -framework CoreAudio -framework CoreMedia -framework CoreVideo -framework VideoToolbox -Xlinker -rpath -Xlinker @executable_path/../Frameworks -Xlinker -dead_strip -o "$app/Contents/MacOS/FilmPlayer"
cp platform/mac-film-player/Info.plist "$app/Contents/Info.plist"
if [[ -L "$resources/assets" ]]; then unlink "$resources/assets"; fi
printf '%s\n' "$root/assets" > "$resources/asset-root.txt"
codesign --force --sign - --timestamp=none "$app/Contents/Frameworks/Syphon.framework"
codesign --force --sign - --timestamp=none "$app"
printf '%s\n' "$app"
