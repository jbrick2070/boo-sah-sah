#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
resolution="${BOO_SYPHON_GRAPH_RESOLUTION:-360}"
case "$resolution" in
    360|1440) ;;
    *) echo 'BOO_SYPHON_GRAPH_RESOLUTION must be 360 or 1440' >&2; exit 2 ;;
esac
tmp=$(mktemp -d "${TMPDIR:-/tmp}/boo-syphon-graph.XXXXXX")
server_pid=''
cleanup() {
    if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
    rm -rf "$tmp"
}
trap cleanup EXIT
mkdir "$tmp/exchange"
commit=f4761677a45b8034a3c2069ec0f3d2553da81fba
git init -q "$tmp/sdk"
git -C "$tmp/sdk" remote add origin https://github.com/Syphon/Syphon-Framework.git
GIT_TERMINAL_PROMPT=0 git -C "$tmp/sdk" fetch -q --depth=1 origin "$commit"
git -C "$tmp/sdk" checkout -q --detach FETCH_HEAD
[[ $(git -C "$tmp/sdk" rev-parse HEAD) == "$commit" ]]
xcodebuild -quiet -project "$tmp/sdk/Syphon.xcodeproj" -scheme Syphon -configuration Release \
    -derivedDataPath "$tmp/build" CODE_SIGNING_ALLOWED=NO ARCHS=arm64 ONLY_ACTIVE_ARCH=YES build >"$tmp/build.log" 2>&1 || {
    cat "$tmp/build.log" >&2; exit 1;
}
frameworks="$tmp/build/Build/Products/Release"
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
for source in platform/mac-film-city-cache/MetalCityBuffers.mm platform/mac-film-city-cache/ExactCityController.mm platform/mac-film-shared-camera/FilmSharedCamera.mm platform/mac-film-original-graph/OriginalOpaqueRenderer.mm platform/mac-film-rotor-wash/RotorWashRenderer.mm platform/mac-film-codec/FilmCodec.mm platform/mac-film-codec/CodecMailbox.mm platform/mac-film-particles/FilmParticleRenderer.mm platform/mac-film-mesh/FilmMeshRenderer.mm platform/mac-film-ray-shadow/FilmRayShadowRenderer.mm platform/mac-shadow-mask/FilmShadowMask.mm; do
    object="$tmp/$(basename "${source%.mm}").o"
    if [[ "$source" == platform/mac-film-original-graph/OriginalOpaqueRenderer.mm || "$source" == platform/mac-film-city-cache/*.mm ]]; then
        xcrun clang++ -std=c++20 -O2 -ffp-contract=off -fobjc-arc -Iinclude -Isrc/core -c "$source" -o "$object"
    else
        xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -Isrc/core -c "$source" -o "$object"
    fi
done
xcrun clang++ -std=c++20 -O2 -fobjc-arc -F"$frameworks" -c platform/mac-syphon-graph/Publisher.mm -o "$tmp/Publisher.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -F"$frameworks" platform/mac-syphon-graph/client.mm \
    -framework Syphon -framework Foundation -framework Metal -Wl,-rpath,"$frameworks" -o "$tmp/client"
xcrun swiftc -O -import-objc-header platform/mac-syphon-graph/Bridging.h \
    platform/mac-syphon-graph/main.swift platform/mac-film-player/SyphonOutput.swift platform/mac-film-integration/FilmPipeline.swift platform/mac-film-tensor/FilmTensorCue.swift platform/mac-film-integration/FilmCodecView.swift platform/mac-taipei/RayProbe.swift \
    "$tmp/cues.o" "$tmp/support.o" "$tmp/json.o" "$tmp/RotorWashRenderer.o" "$tmp/FilmParticleRenderer.o" "$tmp/CityLayout.o" "$tmp/ScenePackets.o" "$tmp/CityPacking.o" "$tmp/CityCache.o" "$tmp/MetalCityBuffers.o" "$tmp/ExactCityController.o" "$tmp/OriginalOpaqueRenderer.o" "$tmp/FilmSharedCamera.o" "$tmp/FilmSceneConstants.o" "$tmp/audio_reactive.o" "$tmp/FilmCamera.o" "$tmp/Progress.o" "$tmp/caustics.o" "$tmp/post.o" "$tmp/m1_scene.o" \
    "$tmp/city_modules.o" "$tmp/bmesh.o" "$tmp/btex.o" "$tmp/baked_physics.o" "$tmp/baked_cloth.o" "$tmp/FilmMeshRenderer.o" "$tmp/FilmRayShadowRenderer.o" "$tmp/FilmShadowMask.o" "$tmp/FilmCodec.o" "$tmp/CodecMailbox.o" "$tmp/Publisher.o" \
    -lc++ -F"$frameworks" -framework Syphon -framework CoreMedia -framework CoreVideo -framework VideoToolbox -Xlinker -rpath -Xlinker "$frameworks" -Xlinker -dead_strip -o "$tmp/server"
server_name="Boo Sah Sah film probe $(basename "$tmp")"
"$tmp/server" "$tmp/film.metallib" "$root/assets" "$tmp/exchange" "$server_name" "$resolution" >"$tmp/server.log" 2>&1 &
server_pid=$!
set +e
"$tmp/client" "$server_name" "$tmp/exchange" "$resolution"
client_rc=$?
if (( client_rc != 0 )); then kill "$server_pid" 2>/dev/null || true; fi
wait "$server_pid"
server_rc=$?
server_pid=''
set -e
cat "$tmp/server.log"
if (( client_rc != 0 || server_rc != 0 )); then
    printf 'Syphon graph test failed: client=%s server=%s\n' "$client_rc" "$server_rc" >&2
    exit 1
fi
