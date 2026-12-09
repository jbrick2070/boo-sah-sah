# Experimental native film player

This is a local integration harness, not a Mac release. It combines the current `mac-film-integration` render graph and `mac-film-mesh` component with `mac-film-audio`'s bounded streaming soundtrack coordinator. It uses the audio presentation-time estimate to select film time; when the estimate is unavailable it holds the last known frame. The window labels the incomplete visual and audio state, and Command-T lists technology status in this player.

Build from the repository root:

```sh
./platform/mac-film-player/build.sh
open "platform/mac-film-player/.build/Boo Sah Sah Experimental.app"
```

The separate [experimental packaging workflow](../mac-film-package/README.md) can assemble a movable app with bundled runtime assets and optional source shaders. The app's generated `asset-root.txt` points to this checkout's existing assets instead of copying them. This keeps the local build small, but it means the app is tied to this checkout and is not distributable. Rebuild if the checkout moves. The ad-hoc signature is only for local execution. The build compiles the current shared render-graph and mesh source, so subsequent changes to those dependencies are picked up on the next build. It builds and bundles the official Syphon framework at pinned commit `f4761677a45b8034a3c2069ec0f3d2553da81fba` with its license. The first build fetches the SDK; later builds reuse the versioned cache in `~/Library/Caches/org.boosahsah.mac-film/Syphon` and can work offline. `BOO_SYPHON_CACHE_DIR` overrides the cache root.

The window has a pause/play button, seek slider, time display, and a soundtrack selector for the four bundled tracks and procedural score. Space pauses, Left/Right seek five seconds, Z/Shift-Z cycle soundtracks, Command-Shift-M mutes, V toggles the codec full-screen view, Option-V toggles its cue monitor, Command-Shift-D toggles the director spotlight pilot, and Command-T opens the technology report. Scene seeks keep songs continuous and rephase the procedural score. Automatic advance cycles the four bundled tracks. The render target is capped at 1440p and the view requests 60 fps; neither its real presentation rate nor complete-film performance has been established.

A separate developer-only `BOO_ORIGINAL_LIVE_SCENE=1` setting selects the full live-control adapter when the director is enabled. It also requires `BOO_ORIGINAL_OPAQUE_DIR` pointing to a validated source shader build. On supported source-opaque cues, a validated frame/timeline/viewport snapshot supplies the same director-driven camera to the sky, fallback mesh and city, fallback glass, original opaque packets, and particles or rotor wash. The source city overlay and source glass, including extended-glass preflight and snapshot bounds, use the same validated camera when active. The partial ray path still requires the neutral-camera fallback. Shanghai police glass with nondefault motion or reduced flash retains its existing fallback. Invalid inputs select the previous neutral graph; a source-pass encoding failure after a shifted draw restarts the entire frame with that fallback. The setting is off by default. Offscreen tests cover 105, 154 and 250 seconds, seek/replay and failure handling; onscreen alignment, complete-film behavior and frame time remain unverified.

The director spotlight pilot is **off by default**. When enabled, it runs the converted Core ML model asynchronously and applies light tension, bloom and spectral shift only to the source sanctuary spotlight haze during 150–195 seconds. It uses valid recent source-block audio RMS or the analytical fallback, and waits for the requested seek sequence in the presentation clock before accepting a new timeline. A stale inference sample falls back to scripted direction. The technology report distinguishes the selected source and fallback; the Core ML execution device remains unverified. The pilot has passed a headless graph test but has not yet been checked on screen, timed with playback, or connected to other scene controls.

The codec views are off by default. Full-screen selects the live hardware round trip when a sufficiently recent decoded frame is ready; otherwise it shows the original-style shader substitute. The cue monitor displays the same effect as a 19% upper-right inset only during 245–275 seconds. This approximates the Windows telemetry monitor; external video, A/B mode and its HUD label are not ported. The status line and technology sheet distinguish a completed hardware frame from the shader fallback. Seeks, view changes and frame discontinuities invalidate the cache; results more than two submitted frames old are rejected. A bounded GPU cache holds a recent frame while the next one processes.

Syphon clean output is **off by default**. Playback → “Syphon Clean Output On / Off” (Command-Shift-Y) enables a discoverable local server named “Boo Sah Sah Clean Film”. It shares the current BGRA8 film canvas without the codec view or AppKit controls; because Syphon uses discoverable IOSurface identifiers, other local Syphon clients can access it while enabled. The technology report distinguishes off, resetting, server failure, and GPU-completed submissions, and reports whether the SDK detects a client. A completed GPU command or connected client does not prove that a receiver displayed a frame. Only one publication may be in flight; busy frames are skipped. The Syphon framework adapts to the canvas dimensions. A seek retires and restarts the server after pending GPU work drains; clients may retain the old picture or need to reconnect. Turning output off also waits asynchronously for outstanding work before retiring the server. It is an experimental local feature: the headless cross-process graph probe has passed, but this player integration, OBS interoperability, resize/seek behavior in a real receiver, sustained frame rate, and HDR output remain unverified.

At 250 seconds on this M6, an offscreen 1440p 60 Hz paced profile of 120 frames per mode measured GPU p95 5.54 ms with codec off, 5.77 ms for forced shader fallback, 5.80 ms with the previous mailbox flow, and 5.81 ms with same-buffer replacement; work-wall p95 was 6.46, 6.76, 6.78 and 6.73 ms respectively. Both mailbox flows used hardware output for all 120 frames in this run; the replacement accepted 120 next-frame submissions. An earlier shorter run used shader fallback for 10 of 30 frames, so visible alternation is still possible when work runs late. This is one incomplete scene, not a full-film or presented-frame benchmark.

A muted automation check can be run without changing system volume:

```sh
"platform/mac-film-player/.build/Boo Sah Sah Experimental.app/Contents/MacOS/FilmPlayer" --muted --verify
```

The soundtrack controls can be checked independently of drawable availability:

```sh
"platform/mac-film-player/.build/Boo Sah Sah Experimental.app/Contents/MacOS/FilmPlayer" --muted --verify-audio
```

On this M6 in the locked session, the audio-only check passed the presentation estimate, pause, a song-continuous scene seek, track selection/cycling and synth selection with the output muted. It invokes control actions programmatically; it does not establish audible playback or visible interaction. The separate full `--verify` check failed with zero draw callbacks, zero GPU completions and zero drawable presentation observations on the latest attempt. Do not interpret the audio-only pass as a visual or full-player pass.

The incomplete partial ray-shadow path is off by default. A request using
`--ray-shadow` currently falls back because its static acceleration structure
does not match the animated main orchid. The Technologies panel reports the
reason; the baseline image continues without that pass.

Earlier automated full-player checks did not establish presented drawables. A later on-screen inspection observed the experimental player advancing and the Command-T sheet opening. It did not establish full-film visual quality, all controls, audible sound or 60 fps.

The experimental background remains derived from the original Taipei raster preview outside selected intervals. Shanghai and Shenzhen use partial source-derived night skies and clouds; early dawn uses a neutral slate placeholder with far depth. Taipei sanctuary uses a source-derived night sky, clouds and spotlight haze with neutral tensor fallback and an optional limited director; later dawn uses the source-derived sky, clouds and window pass, all with documented gaps. The 295–301 second orbital insert uses a Metal translation of the original screen-space station, Earth and stars, but has not been compared against a Windows capture. Original backgrounds and occluding environment geometry for the placeholder intervals remain unported. The shared graph uses the full-film camera and only selected mesh assets; it is not the original seven-act renderer, and graphics, lighting, animated assets and cues are incomplete. With the default mesh path, neural caustics are not dispatched during placeholder, Shanghai-sky, Shenzhen-sky, sanctuary-sky, dawn-sky or orbital intervals. The separately enabled original opaque overlay dispatches and binds the full-film field in its supported scenes; scalar and zero-field fallbacks are reported separately. Cloud tint and ordinary fallback meshes do not consume this field. The four bundled FLACs and procedural score are wired into this experimental player; external tracks and Windows shared-reverb parity remain unported or unverified. Decoder failures and underruns appear in the status line. The player requires all four assets and fails with an error if they are unavailable. A/V synchronization and audible playback remain unverified. The clock is an estimate without acoustic loopback validation or proven A/V synchronization. Full-scene ray tracing, path tracing and complete director integration are not present in this player. The particle and codec paths are partial experimental integrations. See `mac-film-integration`, `mac-film-mesh` and `mac-film-audio` for their own current scope and checks.

The separate developer-only `BOO_ORIGINAL_CITY=1` switch, used with
`BOO_ORIGINAL_OPAQUE_DIR`, overlays source city batches on the existing city
for selected cues. It repeats work, retains the old city as fallback and is not
a release-quality scene or performance claim. See `mac-film-original-city`
for cue, depth and cross-device evidence.


For a separate experimental build, the [source glass controls](../mac-film-original-glass/README.md#extended-source-glass) can enable the original orchid and dawn window shaders, followed optionally by the Shanghai police cabin, Shenzhen canopy and dawn crystal. These switches default to off and require the validated external shader batch. The Technologies panel reports preflight, source encoding and fallback status for the extended route.
