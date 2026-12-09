# Native Mac port: current checkpoint

This is an in-progress port based on Boo Sah Sah 2.4.2.0 (`b01f460`), not a
complete Mac release. The separately preserved prototype remains the reference
for the 60-second Taipei preview. The Mac preview incorporates the Windows
handoff's 60 fps target, 1440p ceiling and technology panel. The tested Windows
handoff's shared support changes are reconciled in the common source tree.

## What can be run

- `cd platform/mac-taipei && bash build.sh` builds the native Taipei preview.
  See its README for playback, profiling, and technology-report commands.
- `bash platform/mac-film-core/run-tests.sh` checks the original seven-act cue
  sheet, camera evaluation, and both six-minute procedural score editions. It
  does not provide six-minute audiovisual playback.
- `bash platform/mac-film-audio/verify.sh --offline` and `--live` exercise the
  streaming procedural score foundation; it is not yet tied to film playback
  and its presentation estimate is not physically validated. The separate
  `verify_soundtrack.sh` checks bundled-track streaming; its integration and
  Windows-style track transitions are outstanding.
- `bash platform/mac-assets/verify.sh` checks original mesh and texture assets,
  Metal texture storage and a limited GPU shader-read path.
- `bash platform/mac-mesh-probe/run.sh /tmp/boo-orchid.png` draws the original
  orchid mesh with a diagnostic material and the authored film camera. This is
  not the finished scene renderer.
- `bash platform/mac-film-mesh/verify.sh /tmp/boo-film-mesh.png` tests a
  reusable Metal encoder for original orchid, cathedral, sanctuary, dawn,
  Taipei, basin, Shanghai and Shenzhen meshes and material maps. Its handoff
  describes remaining work.
- `platform/mac-film-city` checks the original generated city layouts against
  Windows and renders diagnostic Metal instance batches. The experimental film
  graph now uses compacted kits and generated instances; city lighting and
  ray tracing remain incomplete.
- `bash platform/mac-film-integration/verify.sh /tmp/boo-film-integration.png`
  tests mesh depth, HDR, bloom and compositing in an experimental offscreen
  graph. Its placeholder background is not the finished film scene.
- `bash platform/mac-film-orbital/verify.sh /tmp/boo-orbital.png` checks the
  source-derived orbital cutaway shader; Windows image parity remains untested.
- `bash platform/mac-film-sanctuary/verify.sh` checks the source-derived
  sanctuary sky. Its evidence folder records a single-frame Windows comparison
  and the substantial remaining whole-scene differences.
- `platform/mac-film-parcel` records the original case, dock and winch-line
  integration and a single-frame Windows comparison; materials remain partial.
- `platform/mac-film-orchid-glass` documents a partial sanctuary glass pass
  and its single-frame Windows comparison; refraction and lighting remain open.
- `bash platform/mac-film-player/build.sh` builds a local, experimental
  audio-driven player using the current graph. It is not a distributable
  release; onscreen playback and controls remain unverified while the Mac is
  locked.
- `bash platform/mac-codec-probe/run.sh` performs a short hardware H.264
  encode/decode round trip on synthetic frames and checks reconstruction error.
- `bash platform/mac-film-codec/verify.sh` tests a worker-thread Metal-texture
  hardware codec round trip and shader fallback; neither is integrated yet.
- `bash platform/mac-texture-probe/run.sh` checks a synchronized, private
  two-process GPU texture handoff using an IOSurface and a Mach right. It is a
  synthetic test, not the film's clean-output feature.
- `bash platform/mac-clean-output/verify.sh` checks actual graph frames through
  a private bundled XPC receiver before codec/UI. It is not yet player-integrated
  and does not establish third-party application interoperability.
- `platform/mac-director-probe` converts the original director model to Core ML
  and checks sampled outputs against OpenVINO CPU. Neural Engine execution and
  film integration are not established.
- `bash platform/mac-scene-ray-probe/run.sh` tests Metal intersections with the
  original orchid geometry against an independent CPU reference; it is not yet
  ray-traced film lighting.
- `bash platform/mac-shadow-probe/run.sh /tmp/boo-shadow.png` tests primary
  and shadow rays on selected original meshes with diagnostic lighting; it is
  not integrated scene lighting.
- `bash platform/mac-shadow-mask/verify.sh /tmp/boo-shadow-mask.png` validates
  a ray-visibility mask using mesh depth. Applying it to the film's separate
  direct-light contribution remains outstanding.
- `bash platform/mac-shadow-material-probe/verify.sh /tmp/boo-shadow-material.png`
  checks a split direct-light prototype against the mesh renderer and CPU
  shadow references; it is not yet part of the player.
- `bash platform/mac-film-ray-shadow/verify.sh /tmp/boo-shadow.png` checks an
  opt-in partial shadow path in the experimental graph. It covers selected
  static geometry from 45–82 seconds and is disabled by default.
- `bash platform/mac-path-probe/run.sh /tmp/boo-path.png` checks diffuse paths
  on selected original geometry against CPU and convergence references. Its
  source-texture/environment mode is partial and not integrated into the film.
- `bash platform/mac-film-path/verify.sh` checks an isolated path component.
  Its additive output can double-count ambient light and must not be used as
  film lighting until the material graph exposes a separate diffuse IBL term.
- `bash platform/mac-film-path-split/verify.sh` checks source-equation diffuse
  IBL replacement without changing direct light or emission. The film graph
  does not yet expose all inputs needed to use this component.
- `bash platform/mac-film-ibl-material/verify.sh` checks isolated diffuse IBL
  material terms against CPU calculations using the original HDR texture.
- `bash platform/mac-film-material-finish/verify.sh` checks selected original
  procedural material finishes; they are not yet wired into the film graph.
- `bash platform/mac-particle-probe/run.sh` compares Metal implementations of
  the authored particle simulation equations with a scalar CPU transcription;
  Windows CUDA output comparison remains outstanding.
- `bash platform/mac-film-particles/verify.sh /tmp/boo-particles.png` checks an
  HDR/depth particle draw. The experimental graph now draws supported particle
  cues; Windows image and CUDA comparisons remain outstanding.
- `bash platform/mac-film-rotor-wash/verify.sh` checks the separate Shenzhen
  rotor-wash draw, now connected to the experimental graph for that act.

On the M6, the Taipei preview's neural path and ray hit/miss probe passed.
In a one-minute 2560×1440 presentation test, it averaged 59.95 fps with
16.67 ms p95 presentation interval, two unpresented callbacks and three still
pending at report. The full measurement and its limits are in the preview
README. The Windows handoff checkout built successfully and 11 selected
software regression cases passed, including an interactive-console WARP
playback rerun. A separate console run passed `BooHardwareIntegrationTests`,
`BooTrilogyCaptures`, `BooFilmCaptures`, `BooInteractiveCaptures`, and
`BooFilmStress`; it used the staged build directory as its working directory so
captures stayed outside the Windows source checkout. `BooResultsDialog` first
failed because its fixture could not locate strings in the multi-config build.
With the test-only resource-path fix in this branch, the original dialog test
passed against an independently compiled patched fixture. A prior staged-assets
rerun also encountered a bounded-exit failure that did not reproduce in two
subsequent runs; its cause remains unverified. Logs are in the PC's
`D:/boo-sah-sah/mac-port-regression-20261208/console-hardware-suite` and
`fixture-fix`. The codec
probe passed on M6 with both hardware status properties true; this does not
establish film integration or sustained codec performance.

## Remaining release work

The full film still needs its actual authored scene geometry, materials,
animation, score playback and cue handling wired into the native renderer, then
image and timing comparisons for all seven acts. Scene ray tracing, path
tracing, particle simulation, Neural Engine director inference, the hardware
codec round trip and a clean texture-sharing output need implementation and
verification in the film. Probes and capability queries must remain clearly
distinguished from effects active in a rendered scene. The remaining Windows
UI and hardware regression checks must also pass before release.
