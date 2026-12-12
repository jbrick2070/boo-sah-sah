# G1: Mac App Store Handoff Checklist

Everything credential-free for Mac App Store packaging is ready (`platform/mac-taipei/BooSahSah.entitlements`, `platform/mac-taipei/Info.plist`, `AppIcon.icns`, and `platform/mac-taipei/package-appstore.sh`). The steps below require your Apple Developer account and must be performed or explicitly approved by you.

## 1. Account & Identifiers to Provide
- **Apple Developer Team ID**: 10-character Team ID from Apple Developer → Membership.
- **Final Bundle ID (`BOO_BUNDLE_ID`)**: register an explicit macOS App ID (e.g. `com.<yourdomain>.boosahsah`) in Certificates, Identifiers & Profiles (no special capabilities required; App Sandbox is declared in entitlements).
- **Build Number (`BOO_BUILD_NUMBER`)**: monotonically increasing integer (`1`, `2`, ...) per version `2.4.2`.

## 2. Signing Identities (Keychain Names Only)
Install both Mac App Store certificates in your login keychain (do not commit private keys or credentials):
- **`BOO_SIGN_IDENTITY`**: `Apple Distribution: <Your Name or Org> (<TEAMID>)`
- **`BOO_INSTALLER_IDENTITY`**: `3rd Party Mac Developer Installer: <Your Name or Org> (<TEAMID>)`

Verify their exact names locally with `security find-identity -v`.

## 3. App Store Connect App Record
Create a macOS app record in App Store Connect with:
- **Name**: `BOO SAH SAH` (subtitle optional, e.g. `The Glass Orchid Protocol`)
- **Primary Language**: English (U.S.); bundled UI supports 25 languages (`assets/strings/*.json`).
- **Bundle ID**: matches `BOO_BUNDLE_ID`.
- **SKU**: e.g. `boosahsah-mac-242` (unique internal identifier).
- **Category**: Primary `Entertainment` (`public.app-category.entertainment`).
- **Minimum OS / Architecture**: macOS 26.0, Apple Silicon (`arm64`) only.
- **Export Compliance**: `ITSAppUsesNonExemptEncryption = false` (already set in `Info.plist`; no custom encryption).
- **App Privacy**: **Data Not Collected** — fully offline, no analytics, no accounts, no network/camera/microphone/file entitlements (`BooSahSah.entitlements` contains only `com.apple.security.app-sandbox = true`).
- **Age Rating**: complete the questionnaire (suggested: **4+** / **9+** depending on how you classify stylized spy-noir visuals; no user-generated content, no internet access, no purchases).
- **Screenshots**: 3 native 1440p renders letterboxed cleanly to Mac App Store's required `2560x1600` (16:10) PNG format are saved under `platform/mac-taipei/store-screenshots/`:
  - `01-taipei_intro-16.png` (Taipei skyline opening)
  - `02-neural_velvet-118.png` (Neural Velvet / Metal 4 SIREN caustics)
  - `03-silicon_rebellion-298.png` (Silicon Rebellion / orbital cutaway)
- **Suggested Description**:
  > BOO SAH SAH — The Glass Orchid Protocol is a six-minute, seven-act real-time spy-noir demoscene film rendered live on Apple Silicon with Metal, Metal 4 tensor caustics, and MetalFX spatial upscaling. Watch the complete 360-second presentation in Family or Midnight edition with a procedural 48 kHz stereo score, instant scene jumps (1–7), scrubbing, and a 25-language interface — completely offline with zero data collection.

## 4. Build, Sign, and Validate Commands
Run these two commands locally once your certificates are installed:

```bash
# 1. Build, sign with Apple Distribution + entitlements, and wrap in a signed .pkg
BOO_BUNDLE_ID="<your.bundle.id>" \
BOO_BUILD_NUMBER="1" \
BOO_SIGN_IDENTITY="Apple Distribution: <Your Name> (<TEAMID>)" \
BOO_INSTALLER_IDENTITY="3rd Party Mac Developer Installer: <Your Name> (<TEAMID>)" \
bash platform/mac-taipei/package-appstore.sh

# 2. Validate against App Store Connect (or drag the .pkg into Apple's Transporter app)
xcrun altool --validate-app \
  -f platform/mac-taipei/.build/appstore/BOO-SAH-SAH-2.4.2.pkg \
  -t macos \
  --apiKey <API_KEY_ID> \
  --apiIssuer <ISSUER_UUID>
```

Confirm before uploading: `pkgutil --check-signature platform/mac-taipei/.build/appstore/BOO-SAH-SAH-2.4.2.pkg` shows your `3rd Party Mac Developer Installer` chain, and `codesign -dv --entitlements - "platform/mac-taipei/.build/appstore/BOO SAH SAH.app"` shows `Apple Distribution` + `com.apple.security.app-sandbox = true`.

## 5. Explicit Upload Step (Only After Your Go-Ahead)
Do **not** upload until `G0` branch/cleanliness items are settled, `--validate-app` succeeds with zero errors, and you explicitly confirm ready to upload:

```bash
xcrun altool --upload-app \
  -f platform/mac-taipei/.build/appstore/BOO-SAH-SAH-2.4.2.pkg \
  -t macos \
  --apiKey <API_KEY_ID> \
  --apiIssuer <ISSUER_UUID>
```

After processing completes in App Store Connect, select the build, attach screenshots/metadata, and click **Submit for Review**.
