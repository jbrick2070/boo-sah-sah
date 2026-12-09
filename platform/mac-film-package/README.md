# Experimental self-contained Mac package

This local packaging workflow assembles the current experimental player into an
app that can be moved independently of the checkout. It is not a completed
six-minute Mac release: the renderer, visual parity, playback and performance
still require the checks listed in the player documentation. The build is
ad-hoc signed for this Mac; it is not Developer ID signed or notarized and is
not a publishing or Steam workflow.

The development build still uses `asset-root.txt` and the checkout. A packaged
app instead prefers `Contents/Resources/assets`, and the director and audio use
the same resolved directory. `assets.txt` lists the 23 original runtime files:
four FLACs, the full-film cue sheet, eight BMESH meshes, three baked physics
files and seven source texture arrays. The compiled Metal library, Core ML
model, Syphon framework and its license are also bundled. Each copied asset's
size and SHA-256 are recorded in `asset-manifest.json`. This excludes unused
MP3 duplicates, Windows binaries, source shaders, localization files, and
other development assets. Review the whitelist when a renderer gains a new
runtime dependency.

From the repository root, choose an output app path that does not exist:

```sh
python3 platform/mac-film-package/package.py "/path/to/Boo Sah Sah Experimental.app"
```

To include an already verified original source-shader build, supply the folder
containing `raster.metallib` and `metal-bindings.json`:

```sh
python3 platform/mac-film-package/package.py "/path/to/Boo Sah Sah Experimental.app" \
  --source-shaders "/path/to/verified-shader-build"
```

The original shader overlay stays off by default. For a package containing
those two files, `BOO_USE_BUNDLED_ORIGINAL=1` selects that bundled directory;
`BOO_ORIGINAL_CITY=1` and `BOO_ORIGINAL_GLASS=1` separately opt in to their
existing experimental passes. An explicit `BOO_ORIGINAL_OPAQUE_DIR` still
wins. The supplied library must come from the separately verified source shader
workflow: packaging checks its copied hashes and whether the renderer can
initialize and encode it, but does not establish the library's source
provenance or whole-film parity.

Before building, the workflow validates inputs, refuses existing output paths,
and requires free space equal to twice the asset size plus a 768 MiB reserve.
Use `--estimate` with the intended output path to check this without building.
All build intermediates live in a private temporary directory beside the output
and are removed on normal success or failure. After a temporary app is built,
assets are copied and hashed, nested and app signatures are verified, and the
app is moved before testing from `/` with a clean environment. The final app
name is reserved with exclusive directory creation; it never replaces an
existing app. An interrupted process may leave its private temporary directory
or an empty reserved app directory for manual removal.

After assembly, this independent check verifies the file list, original asset
and optional shader digests, and ad-hoc code signature. `--render` also runs
the headless smoke test; `--source` tests the optional bundled original shader
path and implies `--render`.

```sh
python3 platform/mac-film-package/verify-bundle.py "/path/to/Boo Sah Sah Experimental.app" --render
python3 platform/mac-film-package/verify-bundle.py "/path/to/Boo Sah Sah Experimental.app" --source
python3 platform/mac-film-package/verify-preflight.py
```

On December 8, 2026, the M6 produced a 365 MiB test package, with the optional
source shader pair, and successfully rechecked it after a second relocation.
The test opened all four FLAC headers, rendered one offline audio block,
initialized the bundled Core ML model, and completed offscreen frames at 30,
86, 105, 175, 250, 300 and 350 seconds. In the opt-in source run, the original
opaque/city passes encoded at 105, 250 and 350 seconds, and the original glass
pass encoded at 105 and 350 seconds. Hash and signature checks passed; changing
a bundled cue was rejected and restoring it restored the signature. The
no-overwrite, missing shader and low-space checks passed before any build ran.
No window or speaker output was used, and the temporary test app was removed.
These checks do not establish audible playback, presentation, full-film image
quality, complete technology coverage, sustained frame rate or release readiness.

### Optional original ray shader

Supply both previously verified build directories to include the original opaque ray shader in a new experimental app.

```sh
python3 platform/mac-film-package/package.py "/path/to/Boo Sah Sah Rays.app" \
  --source-shaders "/path/to/raster-work/build" --ray-shaders "/path/to/ray-work/out"
python3 platform/mac-film-package/verify-bundle.py "/path/to/Boo Sah Sah Rays.app" --rays
```

This adds the native ray support objects and copies only `PSRay.metallib` and `slots.json` into `Contents/Resources/original-ray-shaders`. The packager checks the 22 required bindings, copies and hashes both files, then requires an actual GPU-completed draw on the packaging Mac. A build with no `--ray-shaders` leaves the ray objects out, even if the calling shell enabled them. The payload must come from the [verified ray conversion](../mac-film-ray-query/). Matching digests verify the copy and do not authenticate its shader source.

At runtime select `BOO_USE_BUNDLED_ORIGINAL=1`, `BOO_ALLOW_PARTIAL_RAY_SCENE=1` and `BOO_ORIGINAL_LIVE_SCENE=1`, then enable the director in Playback. An explicit `BOO_ORIGINAL_RAY_DIR` wins over the bundled location. The default remains off. The Technologies window distinguishes the original shader from the separate partial shadow pass. See the [player ray status and coverage notes](../mac-film-ray-player/) for the fallback and timing limits.


The same ray-enabled package can select the [original diffuse path levels](../mac-film-ray-player/#original-diffuse-path-controls) through Playback or `BOO_ORIGINAL_PATH_LEVEL`. It needs no additional metallib. The ray audit checks the original High marker on a completed Metal command, compares Off, Low, Medium and High on the same live scene, and verifies raster fallback when practical lights are active or the library is missing. A package assembled without `--ray-shaders` omits both optional ray and path support.

## Optional original spatial resolve

To include the [verified source spatial resolve](../mac-film-ray-resolve/), add `--resolve-shaders /path/to/history/build` alongside `--source-shaders /path/to/raster/build` and `--ray-shaders /path/to/ray/out`. [compile-wired.sh](../mac-film-history/compile-wired.sh) produces the history build. Only `history.metallib`, `bindings.json` and `translation.json` travel with the package. The builder checks source hashes, the reflected shader ABI, and the digest of each copied resource. The relocated package test renders offscreen before installation. The feature remains off by default.

Select bundled spatial filtering by adding `BOO_USE_BUNDLED_RESOLVE=1` to the existing bundled-ray environment. This requires `BOO_USE_BUNDLED_ORIGINAL=1`, `BOO_ALLOW_PARTIAL_RAY_SCENE=1`, `BOO_ORIGINAL_LIVE_SCENE=1` and a live director, as ordinary source rays do. An explicit `BOO_ORIGINAL_RAY_RESOLVE_DIR` selects an external verified build instead. The player checks all three bundled resource digests against the package manifest before selecting its internal directory. An invalid resolve leaves fully lit original rays available. Existing geometry or timing guards can still require raster fallback.

Run `python3 platform/mac-film-package/verify-bundle.py "/path/to/New.app" --resolve` to check the ad-hoc signature, digests and relocated shader output. The headless test exercises normal and High path modes, a seek, missing input, and damaged resolve files in a separate scratch directory. The player uses current-frame spatial filtering. Progressive sampling remains available only to an explicit frozen-frame graph caller. It is never enabled by this package option.

The 2026-12-08 M6 headless recheck built the ad-hoc signed experimental app
at `6ab3e98` with all three optional shader sets and 23 runtime assets.
The packaged app passed its smoke tests after the packaging move and an
independent second relocation. The original ray draw and High four-path GPU
marker were observed on eligible opaque surfaces at 105 seconds. The
bundled spatial resolve completed on the GPU. Missing or tampered resolve
resources preserved the ray control image. Practical lights at 250 seconds
kept the exact raster control when the ray overlay fell back. These checks
cover relocatable resources and selected GPU paths at the tested samples.
The temporary bundle was removed after the test.

The 2026-12-09 retest built `e48b8ad` on the M6 with the raster, ray and
resolve payloads. The relocated 367 MiB test app and an independent second
relocation passed the ad-hoc signature and all 23 asset and seven shader
resource digests. Its bundled assets rendered seven offscreen samples from
30 to 350 seconds and produced offline audio. The High path at 105 seconds
wrote its four-path GPU marker and the original spatial resolve completed.
Missing High shader inputs, missing or damaged resolve resources, and the
practical-light conflict at 250 seconds restored their matching raster or
ray controls. The asset manifest SHA-256 was
`f18407a470fb23c74c269976e82cc6837ce507017c858d3d4cfb00ade5019a75`.
These checks ran without a window or audio output. Presented playback and
release signing still require verification.
All seven preflight unit tests passed, and the scratch bundle was removed
after recording the checks.
