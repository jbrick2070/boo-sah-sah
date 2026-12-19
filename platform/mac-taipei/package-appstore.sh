#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Keep the isolated, credential-free HUD path out of the release build and
# its destructive staging step. Reject typos before touching either app.
case "$#:${1:-}" in
    0:) ;;
    1:--hud) exec /bin/bash ./package-hud-local.sh ;;
    *) echo "Usage: bash package-appstore.sh [--hud]" >&2; exit 2 ;;
esac

build=".build"
src_app="$build/Taipei Preview.app"
stage_dir="$build/appstore"
store_app="$stage_dir/BOO SAH SAH.app"
entitlements="$PWD/BooSahSah.entitlements"
version="${BOO_VERSION:-$(plutil -extract CFBundleShortVersionString raw Info.plist)}"
build_number="${BOO_BUILD_NUMBER:-$(plutil -extract CFBundleVersion raw Info.plist)}"
bundle_id="${BOO_BUNDLE_ID:-}"
sign_identity="${BOO_SIGN_IDENTITY:-}"
installer_identity="${BOO_INSTALLER_IDENTITY:-}"
out_pkg="$stage_dir/BOO-SAH-SAH-${version}.pkg"

# Validate release inputs before rebuilding or replacing any staged artifacts.
fail() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
[[ $version =~ ^[0-9]+(\.[0-9]+){1,2}$ ]] || fail "Invalid BOO_VERSION"
[[ $build_number =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || fail "Invalid BOO_BUILD_NUMBER"
[[ -z "$bundle_id" || $bundle_id =~ ^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$ ]] || fail "Invalid BOO_BUNDLE_ID"
if [[ ! -f "$entitlements" ]]; then
    echo "ERROR: Missing entitlements file at $entitlements" >&2
    exit 1
fi
plutil -lint "$entitlements" >/dev/null

signing_entitlements="$entitlements"
if [[ -n "${BOO_PROFILE:-}" ]]; then
    [[ -f "$BOO_PROFILE" ]] || fail "BOO_PROFILE not found: $BOO_PROFILE"
    profile_dir="$(mktemp -d "${TMPDIR:-/tmp}/boo-profile.XXXXXX")"
    trap 'rm -rf "$profile_dir"' EXIT
    cp "$BOO_PROFILE" "$profile_dir/embedded.provisionprofile"
    profile_plist="$profile_dir/profile.plist"
    security cms -D -i "$profile_dir/embedded.provisionprofile" > "$profile_plist"
    profile_appid="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.application-identifier' "$profile_plist")"
    profile_team="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.team-identifier' "$profile_plist")"
    target_id="${bundle_id:-$(plutil -extract CFBundleIdentifier raw Info.plist)}"
    [[ "$profile_appid" == "$profile_team.$target_id" ]] ||
        fail "Profile is for $profile_appid but the app bundle ID is $target_id"
    signing_entitlements="$profile_dir/signing.entitlements"
    cp "$entitlements" "$signing_entitlements"
    /usr/libexec/PlistBuddy -c "Add :com.apple.application-identifier string $profile_appid" "$signing_entitlements"
    /usr/libexec/PlistBuddy -c "Add :com.apple.developer.team-identifier string $profile_team" "$signing_entitlements"
fi

# (a) Release build via build.sh (arm64, macOS 26.0 deployment target)
echo "==> Building release app (arm64)..."
bash build.sh

archs="$(lipo -archs "$src_app/Contents/MacOS/TaipeiPreview")"
if [[ "$archs" != "arm64" ]]; then
    echo "ERROR: Expected arm64-only binary, got: $archs" >&2
    exit 1
fi

# (b) Stage an idempotent App Store copy, rewrite Info.plist from env, and prune non-store files
echo "==> Staging $store_app..."
rm -rf "$stage_dir"
mkdir -p "$stage_dir"
ditto "$src_app" "$store_app"

rm -rf "$store_app/Contents/_CodeSignature"
find "$store_app" \( \
    -name '*.mp3' -o \
    -name 'bphys_ref' -o \
    -name 'birds_ref' -o \
    -name '*.spv' -o \
    -name '*.air' -o \
    -name '*.metal' -o \
    -name '*.o' -o \
    -name '.DS_Store' \
\) -delete

plist="$store_app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleName BOO SAH SAH" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName BOO SAH SAH" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $version" "$plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $build_number" "$plist"

if [[ -n "$bundle_id" ]]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $bundle_id" "$plist"
else
    echo "WARNING: BOO_BUNDLE_ID is unset; keeping placeholder CFBundleIdentifier ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$plist"))."
    echo "WARNING: Set BOO_BUNDLE_ID to your registered App Store bundle ID before submission."
fi

plutil -lint "$plist" >/dev/null
xattr -cr "$store_app"

# (c) Codesign inner code first, then the app bundle with hardened runtime + App Sandbox entitlements
effective_sign_identity="${sign_identity:--}"
sign_flags=(--force --options runtime)
if [[ "$effective_sign_identity" == "-" ]]; then
    echo "WARNING: BOO_SIGN_IDENTITY is unset; ad-hoc signing with '-' — result is NOT store-signed!"
    sign_flags+=(--timestamp=none)
else
    sign_flags+=(--timestamp)
fi

main_exec="$store_app/Contents/MacOS/TaipeiPreview"
while IFS= read -r -d '' inner; do
    if [[ "$inner" == "$main_exec" ]]; then
        continue
    fi
    if file -b "$inner" | grep -q "Mach-O"; then
        echo "==> Signing inner Mach-O: $inner"
        codesign "${sign_flags[@]}" --sign "$effective_sign_identity" "$inner"
    fi
done < <(find "$store_app/Contents" -type f -print0)

# Mac App Store builds need an embedded provisioning profile and matching application/team identifiers.
if [[ -n "${BOO_PROFILE:-}" ]]; then
    cp "$profile_dir/embedded.provisionprofile" "$store_app/Contents/"
    # A browser-downloaded profile carries com.apple.quarantine, which App Store processing rejects (91109).
    xattr -cr "$store_app"
    echo "==> Embedded provisioning profile for $profile_appid"
else
    echo "WARNING: BOO_PROFILE is unset; the bundle has no provisioning profile and will not validate for the Mac App Store."
fi

echo "==> Signing app bundle ($effective_sign_identity) with BooSahSah.entitlements..."
codesign "${sign_flags[@]}" --entitlements "$signing_entitlements" --sign "$effective_sign_identity" "$store_app"
codesign --verify --deep --strict --verbose=2 "$store_app"
attributes="$(xattr -lr "$store_app")"
if [[ "$attributes" == *com.apple.quarantine* ]]; then
    echo "ERROR: quarantine attribute present in the store bundle" >&2
    exit 1
fi

# (d) Build Mac App Store installer package (.pkg)
if [[ -n "$installer_identity" ]]; then
    echo "==> Building signed installer package: $out_pkg"
    productbuild --component "$store_app" /Applications --sign "$installer_identity" "$out_pkg"
else
    echo "WARNING: BOO_INSTALLER_IDENTITY is unset; building an UNSIGNED .pkg — result is NOT store-signed!"
    productbuild --component "$store_app" /Applications "$out_pkg"
fi

# (e) Print exact next steps for the user without running any Apple upload/validation tools
cat <<EOF

==> Packaged artifacts:
  App: $PWD/$store_app
  Pkg: $PWD/$out_pkg

==> Next commands (run manually when ready with your real Apple Developer identities):
  1. Re-package with your real bundle ID, build number, and keychain signing identities:
     BOO_BUNDLE_ID="<your.bundle.id>" \\
     BOO_VERSION="$version" \\
     BOO_BUILD_NUMBER="<build-number>" \\
     BOO_PROFILE="/absolute/path/to/app.provisionprofile" \\
     BOO_SIGN_IDENTITY="Apple Distribution: <Your Name> (<TEAMID>)" \\
     BOO_INSTALLER_IDENTITY="3rd Party Mac Developer Installer: <Your Name> (<TEAMID>)" \\
     bash platform/mac-taipei/package-appstore.sh

  2. Validate the signed package (or use Apple's Transporter app):
     xcrun altool --validate-app -f "$PWD/$out_pkg" -t macos --apiKey <API_KEY_ID> --apiIssuer <ISSUER_UUID>

  3. Upload to App Store Connect (only after validation passes and you are ready to submit):
     xcrun altool --upload-app -f "$PWD/$out_pkg" -t macos --apiKey <API_KEY_ID> --apiIssuer <ISSUER_UUID>
EOF
