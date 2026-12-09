# Mac App Store readiness plan

**Status: planning only; the experimental player is not ready for submission.**
Reviewed 8 December 2026 against Apple’s published rules and the local worktree
at `be08752` plus concurrent, uncommitted Mac-port work. Recheck both the final
commit and Apple’s rules before an eventual release. This plan does not authorize
an App Store Connect change, enrollment, signing with a distribution identity,
upload, submission, or Steam publishing.

The product is a real-time, interactive film renderer with playback, soundtrack
and technology controls. Apple’s [guideline 4.2](https://developer.apple.com/app-store/review/guidelines/)
says an app needs lasting entertainment or utility and directs an app that is
simply a movie or song to the iTunes Store. This is a **review risk**, not a
finding that Apple would classify this renderer as a movie: the finished product
and review notes must clearly demonstrate its actual interactive capabilities.
Do not represent diagnostic probes or experimental options as completed film
features.

## Current evidence and gaps

- `platform/mac-film-package/package.py` builds a movable, resource-hashed,
  **ad-hoc signed experimental** app. Its previous seven offscreen screenshots
  and relocation checks are useful but do not establish audible six-minute
  playback, whole-film visual fidelity, display pacing, or release readiness.
  The [six-minute source-raster audit](../platform/mac-film-playback-audit/evidence/2026-12-08-source-prewarm.md)
  reached the end at 59.990 observed fps and 1080p after glass prewarming.
  Two opening callbacks had zero presentation timestamps, so the strict
  audit failed. The run was muted and ray and path tracing were off. The
  user-reported wall, orchid and flickering-texture issues still require
  visual review and fixes. Preserve the verified prototype and full effects
  during performance and visual testing.
- The local player build uses `codesign --sign -`, bundles a pinned Syphon
  framework and compiles `metal4.0` stages. The experimental `Info.plist` has a
  temporary bundle ID, name, and build number, but no short version, minimum OS
  declaration or app icon setting. No project-owned `.entitlements` or
  `PrivacyInfo.xcprivacy` was found in the tracked checkout. An actual final
  archive, installed entitlements, distribution certificate, account membership,
  App Store record and sandboxed behavior have **not** been verified.
- The build machine currently reports Xcode 27.2 and macOS SDK 27.2. Apple’s
  [published April 2026 minimum SDK notice](https://developer.apple.com/support/upcoming-requirements/requirement-20260428a)
  lists iOS, iPadOS, tvOS, visionOS and watchOS, **not macOS**; do not infer a
  Mac-specific 26-SDK deadline from that notice. Check the then-current macOS
  upload requirement at release. Metal 4.0 targets macOS 26 according to the
  [Metal language specification](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf).
  Choose and actually test the supported deployment target and GPU families;
  the single M6 result does not establish broader compatibility.

## Work in order

1. **Complete and verify the product.** Finish the seven-act scene, animation,
   effects, cues, score, navigation and audio behavior, then perform an actual
   uninterrupted six-minute run, on-screen shot review, seeks, pause/resume,
   loop/end behavior, custom soundtrack playback, accessibility and failure
   recovery. Capture presented frame timing and image evidence at the chosen
   defaults, without competing load; assess sustained frame time against the
   requested 60 fps and 1440p ceiling. Verify each hardware feature in the real
   scene and its fallback. ANE execution, complete scene rays/path tracing,
   MetalFX integration, codec output, and Syphon receiver presentation require
   their own evidence; an isolated probe is not equivalent. The
   [Windows base Release regression](mac-port-windows-regression.md) passed
   for the current shared source inputs. Repeat it after further shared
   changes before release.

2. **Create a store-specific build configuration.** Use Xcode-supported archive
   and distribution tooling, a stable product bundle ID, release versions,
   icon, truthful minimum OS and supported architectures. Bundle every required
   film, cue, physics, model, shader and license resource; remove the development
   `asset-root.txt` checkout dependency. Preserve the original visual quality
   and keep optional effects available when their supported hardware and exact
   inputs are present. Replace environment-variable-only product features with
   clear, reviewable in-app settings and descriptions; development-only switches
   and verification entry points need an explicit release audit. Apple requires
   a self-contained single app and prohibits hidden or undocumented functionality
   under [guidelines 2.4.5 and 2.5.19](https://developer.apple.com/app-store/review/guidelines/).
   Build and test the exact archive to be shipped; asset and shader hashes verify
   copying, not ownership or source provenance.

3. **Sandbox and file access.** Add `com.apple.security.app-sandbox` and only
   capabilities actually needed. App Sandbox is mandatory for Mac App Store
   distribution; see [Apple’s sandbox documentation](https://developer.apple.com/documentation/xcode/configuring-the-macos-app-sandbox).
   The custom soundtrack picker already uses `NSOpenPanel`, but its current
   selected-file lifetime is not tested under sandbox. Give user-selected audio
   read-only access, retain the granted scope through asynchronous decoding and
   streaming, and release it after use. Use security-scoped bookmarks only if
   access must persist across launches; handle stale, revoked and missing files.
   Follow [Apple’s selected-file guidance](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox).
   Test bundled resources, custom audio, fullscreen, devices, preferences and
   all fallbacks in a genuinely signed, sandboxed build. Do not request broad
   file or network permissions without an actual feature need.

4. **Resolve Syphon interoperability rather than assume it works.** The app
   embeds Syphon at pinned revision `f4761677a45b8034a3c2069ec0f3d2553da81fba`
   and copies its BSD-style notice. Apple documents restrictions on distributed
   notifications carrying `userInfo` in its [sandbox guide](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox).
   Syphon’s [still-open sandbox issue](https://github.com/Syphon/Syphon-Framework/issues/10)
   reports discovery and messaging limitations; the report began in 2014 and is
   not proof of how this pinned revision behaves on this Mac today. Audit the
   pinned implementation. An [isolated ad-hoc sandbox matrix](../platform/mac-syphon-sandbox/)
   now confirms local incompatibility: the sandboxed sender failed to initialize,
   and a sandboxed receiver discovered an unsandboxed sender but received no
   matching test frame. Both processes were independently checked for sandbox
   confinement. The [instrumented pinned-source diagnostic](../platform/mac-syphon-sandbox-diagnose/)
   identified the first failing call as `CFMessagePortCreateLocal`. It returned
   null during sandboxed sender startup without an OS denial reason. The
   headless matrix reproduced the same interoperability results on 9 December.
   OBS, a distribution-signed build, and App Review remain unverified. Test a
   documented, review-compatible solution and the final signed sender with
   real external receivers, including discovery, frame receipt, seek, resize and
   exit. Preserve the existing feature while resolving the distribution choice.

5. **Signing and package verification.** Determine the owner’s actual developer
   team and available credentials without requesting or handling passwords.
   Configure the selected explicit App ID, provisioning and Mac App Distribution
   signing; sign embedded frameworks before the app and produce the App Store
   archive/installer with Xcode’s distribution workflow. If manually producing a
   store installer, Apple specifies a Mac Installer Distribution identity. See
   [Apple’s certificate overview](https://developer.apple.com/help/account/certificates/certificates-overview/),
   [provisioning instructions](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile),
   and [packaging guidance](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution).
   Verify nested code signatures, entitlements, installed bundle, resource
   digests, clean launch, and absence of `com.apple.quarantine` on every bundled
   file. Apple lists quarantine as an [upload requirement](https://developer.apple.com/support/upcoming-requirements/).
   Developer ID and notarization are a separate direct-distribution route, not
   proof of Mac App Store signing or approval.

6. **Privacy, third-party code and rights.** Inventory the final linked code,
   API calls and data flows, including Syphon, imported audio, Core ML and any
   telemetry; do not assert “no data collected” before that audit. Prepare the
   required public privacy-policy URL and accurate App Privacy disclosures using
   [Apple’s privacy guidance](https://developer.apple.com/app-store/app-privacy-details/).
   Audit required-reason API and SDK manifests/signatures against the current
   platform-specific rules; Apple’s [required-reason page](https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api)
   explicitly names iOS-family platforms, so macOS applicability must be checked
   for the actual build rather than assumed. If a manifest is applicable, put it
   at the [documented macOS location](https://developer.apple.com/documentation/bundleresources/adding-a-privacy-manifest-to-your-app-or-third-party-sdk).
   Recheck [Apple’s SDK list](https://developer.apple.com/support/third-party-SDK-requirements/)
   for every final dependency; Syphon was not named in that list when reviewed.

   The repository identifies Jeffrey A Brick as author and licenses the four
   FLACs and cue sheets under **CC BY-NC 4.0** (`LICENSE-ASSETS.md`). Confirm that
   the submitting rights holder controls all necessary commercial distribution
   rights and any collaborators’ rights; copyright ownership can permit a
   separate grant, but the public noncommercial license alone does not grant
   commercial rights to unrelated distributors. Audit the exact package’s MIT,
   Syphon, NVIDIA RTXDI-derived shader, Poly Haven, OpenStreetMap and terrain
   notices and obligations. The current asset whitelist and builder copy the
   Syphon notice but do not explicitly stage the repository’s general license,
   asset license or `map-data/` notices. Determine which obligations apply to
   the final binary and bundle/document them; do not infer clearance from hashes.
   Apple’s [intellectual-property rules](https://developer.apple.com/app-store/review/guidelines/)
   require rights to included content and services.

7. **Prepare the listing only after the experience is stable.** Draft accurate
   description and feature/technology claims, the app-like interaction and
   reviewer instructions, product icon, screenshots of the actual final app,
   support URL, privacy policy and age-rating answers. Determine pricing and
   availability separately; review applicable Apple rules if digital purchases
   are later added. Apple requires at least one qualifying screenshot under its
   [screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/).
   Follow Apple’s current app completeness and metadata rules, and document any
   required optional hardware or receiver for review. Polish the HUD and visual
   presentation **last**, after functionality, correctness and sustained
   playback are verified.

## Decision and verification record to complete later

- Record the supported Mac/OS matrix and evidence for default settings, including
  constrained hardware and unsupported-feature fallbacks.
- Record the final bundle’s exact commit, toolchain, dependency versions,
  entitlement and privacy inventory, resource/license manifest, and test logs.
- Record actual sandboxed Syphon receiver results and the chosen compatible
  distribution design. Do not treat an old upstream issue as a current test.
- Record who holds soundtrack/cue rights and which third-party notices apply.
- Confirm the developer team, bundle identifier, pricing/territories and legal
  business details through the owner at the appropriate later stage.
- Submission, App Store Connect edits and publishing remain untouched.
