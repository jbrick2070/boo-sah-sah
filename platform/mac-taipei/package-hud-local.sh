#!/bin/bash
# Invoked by package-appstore.sh --hud. Reuse the parity preview as built.
# All paths are absolute or relative to platform/mac-taipei. The output
# directory must be a new, direct child of .build, e.g. .build/hud-local-01.
set -euo pipefail
cd -P "$(dirname "$0")"
export LC_ALL=C

fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
require_file() { [[ -f "$1" && -s "$1" ]] || fail "Missing or empty file $1"; }

src="${BOO_HUD_SOURCE_APP:?Supply the built parity preview path}"
stage="${BOO_HUD_STAGE:?Supply a new directory inside .build}"
bundle="${BOO_BUNDLE_ID:?Supply the local bundle ID}"
version="${BOO_VERSION:?Supply the version}"
number="${BOO_BUILD_NUMBER:?Supply the build number}"
[[ $bundle =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || fail "Invalid bundle ID"
[[ $version =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || fail "Invalid version"
[[ $number =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || fail "Invalid build number"

# Reserve the destination atomically with mkdir below. Never follow a
# .build symlink, stage inside an old app, or reuse the release directory.
[[ -d .build && ! -L .build ]] || fail "Expected a local .build directory"
stage="${stage%/}"
leaf="${stage##*/}"
[[ "$stage" == */* && "$leaf" != . && "$leaf" != .. && -n "$leaf" ]] || fail "Invalid HUD stage"
case "$leaf" in
    [aA][pP][pP][sS][tT][oO][rR][eE]) fail "Reserved release stage" ;;
esac
[[ "$(cd -P "${stage%/*}" && pwd -P)" == "$PWD/.build" ]] || fail "Stage must be directly inside $PWD/.build"
stage="$PWD/.build/$leaf"
[[ ! -e "$stage" && ! -L "$stage" ]] || fail "Stage already exists at $stage"

src="$(cd -P "$src" && pwd -P)"
preview=com.boosahsah.taipei-preview.parity
receiver="Contents/XPCServices/$preview.clean.xpc"
services=("$src"/Contents/XPCServices/*.xpc)
[[ ${#services[@]} == 1 && "${services[0]}" == "$src/$receiver" ]] || fail "Expected the parity clean receiver only"
[[ -z "$(find "$src" -type l -print)" ]] || fail "Unexpected symlinks in source app"
require_file "$src/Contents/Info.plist"
require_file "$src/$receiver/Contents/Info.plist"
[[ "$(plutil -extract CFBundleIdentifier raw "$src/Contents/Info.plist")" == "$preview" &&
   "$(plutil -extract CFBundleExecutable raw "$src/Contents/Info.plist")" == TaipeiPreview &&
   "$(plutil -extract CFBundleIdentifier raw "$src/$receiver/Contents/Info.plist")" == "$preview.clean" &&
   "$(plutil -extract CFBundleExecutable raw "$src/$receiver/Contents/Info.plist")" == FilmCleanReceiver ]] ||
    fail "Unexpected parity app or receiver metadata"
for exe in "$src/Contents/MacOS/TaipeiPreview" "$src/$receiver/Contents/MacOS/FilmCleanReceiver"; do
    [[ -x "$exe" && "$(lipo -archs "$exe")" == arm64 ]] || fail "Expected arm64 executable $exe"
done
grep -aFq BooCleanService "$src/Contents/MacOS/TaipeiPreview" ||
    fail "Rebuild the parity preview with configurable clean receiver support"

resources="$src/Contents/Resources"
for resource in AppIcon.icns Assets.car Taipei.metallib film.metallib film-bindings.json \
    motion.metallib denoise-motion.metallib denoise.metallib fog.metallib shading.metallib radiance.metallib \
    ray-materials/{boo-ray-materials.metallib,conversion.json} ray-history/{history.metallib,bindings.json,translation.json} \
    {MadameN,OrchidDecoder}.mlmodelc/{coremldata.bin,model.espresso.net,model.espresso.weights,model.espresso.shape} \
    madame_n_director.bin neural_networks.bin TaipeiScore-{family,midnight}.wav film_360s.json assets/{manifest.json,cues/film_360s.json}; do
    require_file "$resources/$resource"
done
for asset in ../../assets/{audio/*.flac,meshes/*.bmesh,textures/*.btex,physics/*.bphys}; do
    require_file "$resources/${asset#../../}"
done
for catalog in strings/*.json; do
    require_file "$resources/assets/$catalog"
    for key in mac.demo.denoise mac.demo.interpolation mac.demo.interpolationShown; do
        grep -Fq "\"$key\"" "$resources/assets/$catalog" || fail "Missing $key in $catalog"
    done
done
for file in BooSahSah.entitlements FilmCleanReceiver.entitlements; do
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :com.apple.security.app-sandbox' "$file")" == true ]] ||
        fail "Missing sandbox entitlement in $file"
done
codesign --verify --deep --strict "$src"

mkdir -m 700 "$stage"
app="$stage/BOO SAH SAH.app"
service="$bundle.clean"
xpc="$app/Contents/XPCServices/$service.xpc"
# APFS clones avoid duplicating the film assets. Only edit the new copy.
cp -cR "$src" "$app"
if [[ "$app/$receiver" != "$xpc" ]]; then mv "$app/$receiver" "$xpc"; fi
find "$app" -type f \( -name '*.mp3' -o -name bphys_ref -o -name birds_ref -o -name '*.spv' \
    -o -name '*.air' -o -name '*.metal' -o -name '*.o' -o -name .DS_Store \) -delete
plist="$app/Contents/Info.plist"
plutil -replace CFBundleName -string "BOO SAH SAH" "$plist"
plutil -replace CFBundleDisplayName -string "BOO SAH SAH" "$plist"
plutil -replace CFBundleIdentifier -string "$bundle" "$plist"
plutil -insert BooCleanService -string "$service" "$plist"
plutil -replace CFBundleIdentifier -string "$service" "$xpc/Contents/Info.plist"
for target in "$xpc" "$app"; do
    plutil -replace CFBundleShortVersionString -string "$version" "$target/Contents/Info.plist"
    plutil -replace CFBundleVersion -string "$number" "$target/Contents/Info.plist"
    plutil -lint "$target/Contents/Info.plist" >/dev/null
done
xattr -cr "$app"

# Ignore any release identities or profile variables in the caller's shell.
# Sign the receiver bundle, never just the Mach-O inside it.
flags=(--force --options runtime --timestamp=none --sign -)
codesign "${flags[@]}" --entitlements FilmCleanReceiver.entitlements "$xpc"
codesign "${flags[@]}" --entitlements BooSahSah.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
if [[ -n "$(xattr -lr "$app" | grep -F 'com.apple.quarantine' || true)" ]]; then
    fail "Quarantine attribute found in HUD test bundle"
fi
pkg="$stage/BOO-SAH-SAH-$version.pkg"
productbuild --component "$app" /Applications "$pkg"
printf 'Staged the full app that ships on the Mac App Store.\nSandboxed app (ad-hoc signed, not yet signed for distribution): %s\nUnsigned installer: %s\nDistribution signing, validation and upload are separate steps outside this repository.\n' "$app" "$pkg"
