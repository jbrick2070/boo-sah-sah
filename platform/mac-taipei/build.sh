#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

build=".build"
app="$build/Taipei Preview.app"
binary="$app/Contents/MacOS"
resources="$app/Contents/Resources"
mkdir -p "$binary" "$resources"

stages=(fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment)
metal_objects=()
for stage in "${stages[@]}"; do
    spirv-cross "$build/$stage.spv" --msl --output "$build/$stage.metal"
    xcrun metal -c "$build/$stage.metal" -o "$build/$stage.air"
    metal_objects+=("$build/$stage.air")
done
xcrun metal -std=metal4.0 -c SirenCaustics.metal -o "$build/siren.air"
xcrun metal -std=metal4.0 -c RayProbe.metal -o "$build/ray.air"
metal_objects+=("$build/siren.air" "$build/ray.air")
xcrun metallib "${metal_objects[@]}" -o "$resources/Taipei.metallib"
bash build-film-metallib.sh --quiet
cp "$build/film.metallib" "$resources/film.metallib"
cp "$build/film-bindings.json" "$resources/film-bindings.json"

xcrun clang++ -std=c++20 -O2 -I../../include -c camera.cpp -o "$build/camera.o"
xcrun clang++ -std=c++20 -O2 -I../../src/render -c caustics.cpp -o "$build/caustics.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/render/m1_scene.cpp -o "$build/m1_scene.o"
xcrun clang++ -std=c++20 -O2 -I../../src/render -c post.cpp -o "$build/post.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/audio/engine.cpp -o "$build/audio_engine.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c score.cpp -o "$build/score.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/core/json.cpp -o "$build/json.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c timeline.cpp -o "$build/timeline.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/render/bmesh.cpp -o "$build/bmesh.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/render/btex.cpp -o "$build/btex.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c AssetsBridge.cpp -o "$build/AssetsBridge.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/core/baked_physics.cpp -o "$build/baked_physics.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/render/city_modules.cpp -o "$build/city_modules.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/inference/scripted_director.cpp -o "$build/scripted_director.o"
xcrun clang++ -std=c++20 -O2 -I../../include -I../../src/render -I. -c film/film_core.cpp -o "$build/film_core.o"
xcrun clang++ -std=c++20 -O2 -I../../include -I../../src/render -I. -c film/film_scene.cpp -o "$build/film_scene.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c BakedBridge.cpp -o "$build/BakedBridge.o"
xcrun clang++ -std=c++20 -O2 -I../../include bphys_ref.cpp \
    "$build/baked_physics.o" "$build/city_modules.o" "$build/m1_scene.o" \
    "$build/bmesh.o" "$build/btex.o" "$build/AssetsBridge.o" "$build/BakedBridge.o" \
    -Wl,-dead_strip -o "$build/bphys_ref"
xcrun clang++ -std=c++20 -O2 -I../../include -I../../src/render birds_ref.cpp \
    "$build/m1_scene.o" "$build/city_modules.o" \
    -Wl,-dead_strip -o "$build/birds_ref"
xcrun swiftc -O -import-objc-header PreviewBridging.h main.swift Assets.swift BakedPhysics.swift FilmMeshPass.swift FilmRenderer.swift Transport.swift TaipeiPipeline.swift RayProbe.swift Strings.swift Technologies.swift \
    "$build/camera.o" "$build/caustics.o" "$build/m1_scene.o" "$build/post.o" "$build/audio_engine.o" "$build/score.o" \
    "$build/json.o" "$build/timeline.o" "$build/bmesh.o" "$build/btex.o" "$build/AssetsBridge.o" \
    "$build/baked_physics.o" "$build/city_modules.o" "$build/scripted_director.o" "$build/film_core.o" "$build/film_scene.o" "$build/BakedBridge.o" \
    -lc++ -Xlinker -dead_strip -o "$binary/TaipeiPreview"
rm -f "$resources/TaipeiScore.wav"
"$binary/TaipeiPreview" --render-score family "$resources/TaipeiScore-family.wav"
"$binary/TaipeiPreview" --render-score midnight "$resources/TaipeiScore-midnight.wav"
cp ../../assets/cues/film_360s.json "$resources/film_360s.json"
rm -rf "$resources/assets"
mkdir -p "$resources/assets/meshes" "$resources/assets/textures" "$resources/assets/physics" "$resources/assets/cues" "$resources/assets/strings"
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
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf '%s\n' "$PWD/$app"
