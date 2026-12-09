#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-player.XXXXXX")
trap 'rm -r "$build"' EXIT
app="${FILM_PLAYER_APP:-$root/platform/mac-film-player/.build/Boo Sah Sah Experimental.app}"
resources="$app/Contents/Resources"
mkdir -p "$resources" "$app/Contents/MacOS"
stages=(fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment)
objects=()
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
xcrun metal -c platform/mac-film-particles/FilmParticles.metal -o "$build/particles.air"
xcrun metal -c platform/mac-film-rotor-wash/RotorWash.metal -o "$build/rotor.air"
xcrun metal -c platform/mac-film-codec/CodecKernels.metal -o "$build/codec.air"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$resources/film.metallib"
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
for source in "$build/cues.cpp" "$build/support.cpp" src/core/json.cpp platform/mac-film-city/CityLayout.cpp platform/mac-film-integration/FilmCamera.cpp platform/mac-film-integration/Progress.cpp \
    platform/mac-taipei/caustics.cpp platform/mac-taipei/post.cpp src/render/m1_scene.cpp src/render/city_modules.cpp \
    src/render/bmesh.cpp src/render/btex.cpp src/core/baked_physics.cpp src/audio/engine.cpp; do
    object="$build/$(basename "${source%.cpp}").o"
    xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Isrc/render -Iplatform/mac-taipei -c "$source" -o "$object"
done
for source in platform/mac-film-rotor-wash/RotorWashRenderer.mm platform/mac-film-codec/FilmCodec.mm platform/mac-film-codec/CodecMailbox.mm platform/mac-film-particles/FilmParticleRenderer.mm platform/mac-film-mesh/FilmMeshRenderer.mm platform/mac-film-audio/ManualSoundtrack.mm platform/mac-film-audio/FilmAudioCoordinator.mm \
    platform/mac-film-ray-shadow/FilmRayShadowRenderer.mm platform/mac-shadow-mask/FilmShadowMask.mm; do
    object="$build/$(basename "${source%.mm}").o"
    xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -Isrc/core -c "$source" -o "$object"
done
xcrun swiftc -O -import-objc-header platform/mac-film-player/Bridging.h \
    platform/mac-film-player/main.swift platform/mac-film-integration/FilmPipeline.swift platform/mac-film-integration/FilmCodecView.swift platform/mac-taipei/RayProbe.swift \
    "$build/cues.o" "$build/support.o" "$build/json.o" "$build/RotorWashRenderer.o" "$build/FilmParticleRenderer.o" "$build/CityLayout.o" "$build/FilmCamera.o" "$build/Progress.o" "$build/caustics.o" "$build/post.o" "$build/m1_scene.o" \
    "$build/city_modules.o" "$build/bmesh.o" "$build/btex.o" "$build/baked_physics.o" "$build/engine.o" "$build/FilmMeshRenderer.o" "$build/ManualSoundtrack.o" "$build/FilmAudioCoordinator.o" "$build/FilmRayShadowRenderer.o" "$build/FilmShadowMask.o" "$build/FilmCodec.o" "$build/CodecMailbox.o" \
    -lc++ -framework AVFoundation -framework AudioToolbox -framework CoreAudio -framework CoreMedia -framework CoreVideo -framework VideoToolbox -Xlinker -dead_strip -o "$app/Contents/MacOS/FilmPlayer"
cp platform/mac-film-player/Info.plist "$app/Contents/Info.plist"
if [[ -L "$resources/assets" ]]; then unlink "$resources/assets"; fi
printf '%s\n' "$root/assets" > "$resources/asset-root.txt"
codesign --force --sign - --timestamp=none "$app"
printf '%s\n' "$app"
