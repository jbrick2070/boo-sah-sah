#!/bin/bash
set -euo pipefail
cd /Users/jab/.codex/worktrees/boo-sah-sah-native/boo-sah-sah
output=${1:-"${TMPDIR:-/tmp}/boo-film-integration.png"}
build=$(mktemp -d "${TMPDIR:-/tmp}/boo-film-integration.XXXXXX")
trap 'rm -rf "$build"' EXIT
stages=(fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment)
objects=()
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
xcrun metal -c platform/mac-film-shanghai-sky/ShanghaiSky.metal -o "$build/shanghai-sky.air"
xcrun metal -c platform/mac-film-particles/FilmParticles.metal -o "$build/particles.air"
xcrun metal -c platform/mac-film-rotor-wash/RotorWash.metal -o "$build/rotor.air"
xcrun metal -c platform/mac-film-codec/CodecKernels.metal -o "$build/codec.air"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/codec.air" -o "$build/no-rotor.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/no-sanctuary.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/film.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/no-shenzhen.metallib"
original_objects=()
for stage in "${stages[@]}"; do
    if [[ "$stage" == scene ]]; then original_objects+=("$build/scene-prototype.air"); else original_objects+=("$build/$stage.air"); fi
done
xcrun metallib "${original_objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/prototype-scene.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/shanghai-sky.air" "$build/particles.air" "$build/rotor.air" "$build/codec.air" -o "$build/no-shadow.metallib"
xcrun metallib "${objects[@]}" "$build/siren.air" "$build/ray.air" "$build/mesh.air" "$build/shadow.air" "$build/orbital.air" "$build/dawn.air" "$build/sanctuary.air" "$build/shenzhen-sky.air" "$build/rotor.air" "$build/codec.air" -o "$build/no-particles.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc platform/mac-film-dawn/verify.mm -framework Foundation -framework Metal -o "$build/verify-dawn"
"$build/verify-dawn" "$build/film.metallib"
python3 platform/mac-film-core/translate-cues.py src/core/cues.cpp "$build/cues.cpp"
python3 platform/mac-film-core/extract-support.py "$build/support.cpp"
for source in "$build/cues.cpp" "$build/support.cpp" src/core/json.cpp platform/mac-film-city/CityLayout.cpp platform/mac-film-integration/FilmCamera.cpp platform/mac-film-integration/Progress.cpp \
    platform/mac-taipei/caustics.cpp platform/mac-taipei/post.cpp src/render/m1_scene.cpp src/render/city_modules.cpp \
    src/render/bmesh.cpp src/render/btex.cpp src/core/baked_physics.cpp src/render/baked_cloth.cpp; do
    object="$build/$(basename "${source%.cpp}").o"
    xcrun clang++ -std=c++20 -O2 -ffp-contract=off -ffunction-sections -fdata-sections -Iinclude -Isrc/core -Isrc/render -Iplatform/mac-taipei -c "$source" -o "$object"
done
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude platform/mac-film-sanctuary/verify.mm "$build/m1_scene.o" "$build/city_modules.o" -framework Foundation -framework Metal -Wl,-dead_strip -o "$build/verify-sanctuary"
"$build/verify-sanctuary" "$build/film.metallib"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -Isrc/core -c platform/mac-film-rotor-wash/RotorWashRenderer.mm -o "$build/RotorWashRenderer.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -Isrc/core -c platform/mac-film-particles/FilmParticleRenderer.mm -o "$build/FilmParticleRenderer.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-film-mesh/FilmMeshRenderer.mm -o "$build/FilmMeshRenderer.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-film-ray-shadow/FilmRayShadowRenderer.mm -o "$build/FilmRayShadowRenderer.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -Iinclude -c platform/mac-shadow-mask/FilmShadowMask.mm -o "$build/FilmShadowMask.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -c platform/mac-film-codec/FilmCodec.mm -o "$build/FilmCodec.o"
xcrun clang++ -std=c++20 -O2 -fobjc-arc -c platform/mac-film-codec/CodecMailbox.mm -o "$build/CodecMailbox.o"
xcrun swiftc -O -import-objc-header platform/mac-film-integration/Bridging.h \
    /tmp/boo-shanghai-eval/main.swift /tmp/boo-shanghai-eval/FilmPipeline.swift platform/mac-film-integration/FilmCodecView.swift platform/mac-film-integration/VerifyFilmCodec.swift platform/mac-taipei/RayProbe.swift \
    "$build/cues.o" "$build/support.o" "$build/json.o" "$build/RotorWashRenderer.o" "$build/FilmParticleRenderer.o" "$build/CityLayout.o" "$build/FilmCamera.o" "$build/Progress.o" "$build/caustics.o" "$build/post.o" "$build/m1_scene.o" \
    "$build/city_modules.o" "$build/bmesh.o" "$build/btex.o" "$build/baked_physics.o" "$build/baked_cloth.o" "$build/FilmMeshRenderer.o" "$build/FilmRayShadowRenderer.o" "$build/FilmShadowMask.o" "$build/FilmCodec.o" "$build/CodecMailbox.o" \
    -lc++ -framework CoreMedia -framework CoreVideo -framework VideoToolbox -Xlinker -dead_strip -o "$build/verify"
"$build/verify" "$build/film.metallib" assets /tmp/boo-shanghai-eval
