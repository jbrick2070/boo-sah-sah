#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

build="${BUILD_DIR:-.build}"
app="$build/Taipei Preview.app"
binary="$app/Contents/MacOS"
resources="$app/Contents/Resources"
mkdir -p "$binary" "$resources"

stages=(fullscreen tensor scene bloom-down bloom-up composite-vertex composite-fragment)
metal_objects=()
for stage in "${stages[@]}"; do
    xcrun metal -c "generated/$stage.metal" -o "$build/$stage.air"
    metal_objects+=("$build/$stage.air")
done
xcrun metal -std=metal4.0 -c SirenCaustics.metal -o "$build/siren.air"
xcrun metal -std=metal4.0 -c RayProbe.metal -o "$build/ray.air"
metal_objects+=("$build/siren.air" "$build/ray.air")
xcrun metallib "${metal_objects[@]}" -o "$resources/Taipei.metallib"

xcrun clang++ -std=c++20 -O2 -I../../include -I../../src/core -c camera.cpp -o "$build/camera.o"
xcrun clang++ -std=c++20 -O2 -I../../src/render -c caustics.cpp -o "$build/caustics.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/render/m1_scene.cpp -o "$build/m1_scene.o"
xcrun clang++ -std=c++20 -O2 -I../../src/render -c post.cpp -o "$build/post.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c ../../src/audio/engine.cpp -o "$build/audio_engine.o"
xcrun clang++ -std=c++20 -O2 -I../../include -c score.cpp -o "$build/score.o"
xcrun swiftc -O -import-objc-header PreviewBridging.h main.swift TaipeiPipeline.swift RayProbe.swift Technologies.swift \
    "$build/camera.o" "$build/caustics.o" "$build/m1_scene.o" "$build/post.o" "$build/audio_engine.o" "$build/score.o" \
    -lc++ -Xlinker -dead_strip -o "$binary/TaipeiPreview"
"$binary/TaipeiPreview" --render-score "$resources/TaipeiScore.wav"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
printf '%s/%s\n' "$(cd "$(dirname "$app")" && pwd)" "$(basename "$app")"
