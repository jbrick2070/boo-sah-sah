#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

build=".build"
macos_min="26.0"
target_triple="arm64-apple-macos${macos_min}"
app="$build/Taipei Preview.app"
swift_sources=(main.swift TechnologyHUD.swift TechnologyHUDGate.swift FilmTiming.swift FilmHardware.swift OrchidDecoder.swift FilmHeldHistory.swift)
swift_sources+=(FilmMotionBlur.swift FilmMotionBlurGate.swift FilmMotionPass.swift FilmMotionState.swift)
film_objects="$build"
codec=0
director=0
case "${1:-}" in
    --codec-preview) codec=1; app="$build/Taipei Codec Preview.app" ;;
    --parity-preview) codec=1; director=1; app="$build/Taipei Parity Preview.app" ;;
    "") ;;
    *) echo "Usage: bash build.sh [--codec-preview|--parity-preview]" >&2; exit 2 ;;
esac
if (( codec )); then
    swift_sources+=(-D BOO_FILM_CODEC FilmCodec.swift FilmVideoSession.swift FilmCodecGate.swift)
fi
if (( director )); then
    film_objects="$build/parity"
    mkdir -p "$film_objects"
    swift_sources+=(-D BOO_FILM_DIRECTOR -Xcc -DBOO_FILM_DIRECTOR=1 FilmDirector.swift FilmDirectorGate.swift)
    swift_sources+=(FilmHistoryGate.swift FilmGlassGate.swift)
    swift_sources+=(-D BOO_FILM_FOG FilmFog.swift FilmFogConstants.swift FilmFogGate.swift FilmFogReference.swift)
    swift_sources+=(-D BOO_FILM_TEMPORAL FilmTemporal.swift FilmTemporalGate.swift FilmMotionReference.swift)
    swift_sources+=(FilmDenoise.swift FilmDenoiseCamera.swift FilmDenoiseGate.swift FilmDenoiseReference.swift)
    swift_sources+=(FilmInterpolation.swift FilmInterpolationReference.swift FilmInterpolationGate.swift FilmInterpolationTiming.swift)
    swift_sources+=(-D BOO_FILM_SHADING FilmShading.swift FilmShadingGate.swift)
    swift_sources+=(FilmRadiance.swift FilmRadianceGate.swift FilmRadianceReference.swift FilmLiveHUDGate.swift)
    swift_sources+=(-D BOO_FILM_CLEAN -Xcc -DBOO_FILM_CLEAN=1 FilmCleanFeed.swift FilmCleanGate.swift
                    "$film_objects/FilmCleanOutput.o" -framework IOSurface)
fi
binary="$app/Contents/MacOS"
resources="$app/Contents/Resources"
mkdir -p "$binary" "$resources"

python3 -I shader-cache.py || exit 1
xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c FilmMotion.metal -o "$film_objects/motion.air"
xcrun metallib "$film_objects/motion.air" -o "$resources/motion.metallib"
# The parity player includes the opt-in scene lighting paths. Never bundle
# unverified shader conversions or silently leave the corresponding controls out.
if (( director )); then
    python3 -I shader-cache.py --rays
    xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -DBOO_DENOISE_GUIDES=1 -c FilmMotion.metal -o "$film_objects/denoise-motion.air"
    xcrun metallib "$film_objects/denoise-motion.air" -o "$resources/denoise-motion.metallib"
    xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c FilmDenoise.metal -o "$film_objects/denoise.air"
    xcrun metallib "$film_objects/denoise.air" -o "$resources/denoise.metallib"
    xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c FilmFog.metal -o "$film_objects/fog.air"
    xcrun metallib "$film_objects/fog.air" -o "$resources/fog.metallib"
    xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c FilmShading.metal -o "$film_objects/shading.air"
    xcrun metallib "$film_objects/shading.air" -o "$resources/shading.metallib"
    xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c FilmRadiance.metal -o "$film_objects/radiance.air"
    xcrun metallib "$film_objects/radiance.air" -o "$resources/radiance.metallib"
    # Bundle a private receiver. Sign nested code first, with no file or network grants.
    receiver="$app/Contents/XPCServices/com.boosahsah.taipei-preview.parity.clean.xpc"
    mkdir -p "$receiver/Contents/MacOS"
    cp FilmCleanReceiver.plist "$receiver/Contents/Info.plist"
    objc=(xcrun clang -target "$target_triple" -fobjc-arc -O2 -Wall -Wextra)
    "${objc[@]}" -c FilmCleanOutput.m -o "$film_objects/FilmCleanOutput.o"
    "${objc[@]}" FilmCleanReceiver.m -framework Foundation -framework Metal -framework IOSurface \
        -o "$receiver/Contents/MacOS/FilmCleanReceiver"
    codesign --force --sign - --entitlements FilmCleanReceiver.entitlements "$receiver"
    mkdir -p "$resources/ray-materials" "$resources/ray-history"
    cp "$build"/ray-materials/{boo-ray-materials.metallib,conversion.json} "$resources/ray-materials/"
    cp "$build"/ray-history/{history.metallib,bindings.json,translation.json} "$resources/ray-history/"
fi
shasum -a 256 --check --status <<'CHECKSUMS'
c616aa333f6f14a82a04d8650d57ec0ecdd49675b9bc2efba27668c3195df998  ../../assets/neural/neural_networks.bin
3bb8a733c1fee7f1f3db3bcd988bde6cf775d0a4df77122f94b23b5301294d3e  OrchidDecoder.mlmodel
CHECKSUMS
xcrun coremlcompiler compile OrchidDecoder.mlmodel "$resources" >/dev/null
cp ../../assets/neural/neural_networks.bin "$resources/"
stages=(fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment motion-blur)
metal_objects=()
if (( codec )); then
    xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c FilmCodec.metal -o "$build/codec.air"
    metal_objects+=("$build/codec.air")
fi
for stage in "${stages[@]}"; do
    spirv-cross "$build/$stage.spv" --msl --output "$build/$stage.metal"
    xcrun metal -mmacosx-version-min="$macos_min" -c "$build/$stage.metal" -o "$build/$stage.air"
    metal_objects+=("$build/$stage.air")
done
xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c SirenCaustics.metal -o "$build/siren.air"
xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c RayProbe.metal -o "$build/ray.air"
xcrun metal -std=metal4.0 -mmacosx-version-min="$macos_min" -c RayReceiver.metal -o "$build/ray-receiver.air"
metal_objects+=("$build/siren.air" "$build/ray.air" "$build/ray-receiver.air")
xcrun metallib "${metal_objects[@]}" -o "$resources/Taipei.metallib"
bash build-film-metallib.sh --quiet
cp "$build/film.metallib" "$resources/film.metallib"
cp "$build/film-bindings.json" "$resources/film-bindings.json"

cxx=(xcrun clang++ -target "$target_triple" -std=c++20 -O2)
if (( director )); then
    # Bind the converted model to the source IR used by the numerical test.
    shasum -a 256 --check --status <<'CHECKSUMS'
f919bc523849191bde20812297e40c0735a7685f57525f7d03ed4c3fd8f90aaf  ../../assets/models/madame_n_director.xml
72f7826cf0c8feaffb5b1f462f4b329cfe9be64b522c2025e44d0639c007ccf1  ../../assets/models/madame_n_director.bin
c7a5594099c4e801e69dcbcaf3583d9e2ca7390b1ccb7322dac5aa5bf37acecb  MadameN.mlmodel
CHECKSUMS
    xcrun coremlcompiler compile MadameN.mlmodel "$resources" >/dev/null
    cp ../../assets/models/madame_n_director.bin "$resources/"
    cxx+=(-DBOO_FILM_DIRECTOR=1)
fi
"${cxx[@]}" -I../../include -c camera.cpp -o "$build/camera.o"
"${cxx[@]}" -I../../src/render -c caustics.cpp -o "$build/caustics.o"
"${cxx[@]}" -I../../include -c ../../src/render/m1_scene.cpp -o "$build/m1_scene.o"
"${cxx[@]}" -I../../src/render -c post.cpp -o "$build/post.o"
"${cxx[@]}" -I../../include -c ../../src/audio/engine.cpp -o "$build/audio_engine.o"
"${cxx[@]}" -I../../include -c score.cpp -o "$build/score.o"
"${cxx[@]}" -I../../include -c ../../src/core/json.cpp -o "$build/json.o"
"${cxx[@]}" -I../../include -c timeline.cpp -o "$build/timeline.o"
"${cxx[@]}" -I../../include -c ../../src/render/bmesh.cpp -o "$build/bmesh.o"
"${cxx[@]}" -I../../include -c ../../src/render/btex.cpp -o "$build/btex.o"
"${cxx[@]}" -I../../include -c AssetsBridge.cpp -o "$build/AssetsBridge.o"
"${cxx[@]}" -I../../include -c ../../src/core/baked_physics.cpp -o "$build/baked_physics.o"
"${cxx[@]}" -I../../include -c ../../src/render/city_modules.cpp -o "$build/city_modules.o"
"${cxx[@]}" -I../../include -c ../../src/inference/scripted_director.cpp -o "$build/scripted_director.o"
"${cxx[@]}" -I../../include -I../../src/render -I. -c film/film_core.cpp -o "$film_objects/film_core.o"
"${cxx[@]}" -I../../include -I../../src/render -I. -c film/film_scene.cpp -o "$film_objects/film_scene.o"
"${cxx[@]}" -I../../include -c BakedBridge.cpp -o "$build/BakedBridge.o"
"${cxx[@]}" -I../../include bphys_ref.cpp \
    "$build/baked_physics.o" "$build/city_modules.o" "$build/m1_scene.o" \
    "$build/bmesh.o" "$build/btex.o" "$build/AssetsBridge.o" "$build/BakedBridge.o" \
    -Wl,-dead_strip -o "$build/bphys_ref"
"${cxx[@]}" -I../../include -I../../src/render birds_ref.cpp \
    "$build/m1_scene.o" "$build/city_modules.o" \
    -Wl,-dead_strip -o "$build/birds_ref"
xcrun swiftc -target "$target_triple" -O -import-objc-header PreviewBridging.h "${swift_sources[@]}" Assets.swift BakedPhysics.swift FilmMeshPass.swift FilmRenderer.swift Transport.swift Soundtrack.swift Captions.swift TaipeiPipeline.swift RayProbe.swift RayReceiverAtlas.swift RayReceiverCheck.swift RayLighting.swift RayLightingGate.swift RayDeformGate.swift RayCityGate.swift RayResolve.swift Strings.swift Technologies.swift \
    "$build/camera.o" "$build/caustics.o" "$build/m1_scene.o" "$build/post.o" "$build/audio_engine.o" "$build/score.o" \
    "$build/json.o" "$build/timeline.o" "$build/bmesh.o" "$build/btex.o" "$build/AssetsBridge.o" \
    "$build/baked_physics.o" "$build/city_modules.o" "$build/scripted_director.o" "$film_objects/film_core.o" "$film_objects/film_scene.o" "$build/BakedBridge.o" \
    -lc++ -Xlinker -dead_strip -o "$binary/TaipeiPreview"
rm -f "$resources/TaipeiScore.wav"
"$binary/TaipeiPreview" --render-score family "$resources/TaipeiScore-family.wav"
"$binary/TaipeiPreview" --render-score midnight "$resources/TaipeiScore-midnight.wav"
cp ../../assets/cues/film_360s.json "$resources/film_360s.json"
rm -rf "$resources/assets"
mkdir -p "$resources/assets/meshes" "$resources/assets/textures" "$resources/assets/physics" "$resources/assets/cues" "$resources/assets/strings" "$resources/assets/audio"
cp ../../assets/audio/*.flac "$resources/assets/audio/"
cp ../../assets/meshes/*.bmesh "$resources/assets/meshes/"
cp ../../assets/textures/*.btex "$resources/assets/textures/"
cp ../../assets/physics/*.bphys "$resources/assets/physics/"
# Mac-only strings live in platform/mac-taipei/strings (assets/strings is shared with the Windows build and its 221-key test), merged into the bundle copy:
python3 -I - "../../assets/strings" "strings" "$resources/assets/strings" <<'PYMERGE'
import json,sys,pathlib
base,mac,out=map(pathlib.Path,sys.argv[1:4])
for f in sorted(base.glob("*.json")):
    d=json.loads(f.read_text(encoding="utf-8"))
    m=mac/f.name
    if m.exists(): d["strings"].update(json.loads(m.read_text(encoding="utf-8"))["strings"])
    (out/f.name).write_text(json.dumps(d,ensure_ascii=False,indent=2),encoding="utf-8")
PYMERGE
cp ../../assets/cues/film_360s.json "$resources/assets/cues/film_360s.json"
cp ../../assets/manifest.json "$resources/assets/manifest.json"
# Rasterize the flat orchid artwork once and supply every macOS icon size.
icon_catalog="$build/AppIcon.xcassets"
icon_set="$icon_catalog/AppIcon.appiconset"
mkdir -p "$icon_set"
cp AppIcon.xcassets/Contents.json "$icon_catalog/"
cp AppIcon.xcassets/AppIcon.appiconset/Contents.json "$icon_set/"
sips -s format png AppIcon.svg --out "$icon_set/icon-1024.png" >/dev/null
for icon_size in 16 32 64 128 256 512; do
    sips -z "$icon_size" "$icon_size" "$icon_set/icon-1024.png" \
        --out "$icon_set/icon-$icon_size.png" >/dev/null
done
xcrun actool "$icon_catalog" --compile "$resources" --app-icon AppIcon --platform macosx \
    --target-device mac --minimum-deployment-target "$macos_min" --errors --warnings \
    --output-partial-info-plist "$build/AppIcon-partial.plist"
cp Info.plist "$app/Contents/Info.plist"
if (( director )); then
    plutil -replace CFBundleIdentifier -string com.boosahsah.taipei-preview.parity "$app/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string "BOO SAH SAH Parity Preview" "$app/Contents/Info.plist"
elif (( codec )); then
    plutil -replace CFBundleIdentifier -string com.boosahsah.taipei-preview.codec "$app/Contents/Info.plist"
    plutil -replace CFBundleDisplayName -string "BOO SAH SAH Codec Preview" "$app/Contents/Info.plist"
fi
codesign --force --sign - "$app"
printf '%s\n' "$PWD/$app"
