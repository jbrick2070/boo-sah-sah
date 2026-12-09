# Actual-player playback audit

This harness generates and builds a temporary instrumented copy of the current
experimental player for a real-display check. It leaves the user's existing
app in place. See the [full source-raster run after glass prewarming](evidence/2026-12-08-source-prewarm.md)
for current six-minute playback evidence. The audit player uses a separate bundle identifier. The
instrumentation adds Metal completion/presentation handlers, bounded trace
collection and a test-only control scenario. It can affect performance, so its
measurements describe this instrumented build rather than an exact production
binary. The uninstrumented player and prototype are untouched.

Checks that do not open any player window:

```sh
bash platform/mac-film-playback-audit/verify.sh
python3 platform/mac-film-playback-audit/run.py build
python3 platform/mac-film-playback-audit/run.py build --with-rays
```

The first command tests the analysis thresholds, refusal guards, a window-free
control-state simulation and instrumentation anchor checks against the current
source. The second compiles an isolated temporary player and removes it without
launching it; it normally requires relevant repository inputs to be committed
and clean. For a compile-only
development check, `run.py build --allow-dirty` permits an in-progress tree; it
never creates an eligible playback report. The source generator fails closed if
its player hooks no longer match. Building needs at least 1 GiB free temporary
space; the player build may use the existing pinned Syphon cache.

When the user is ready for a real-window check and the source has been
checkpointed, run the two independent scenarios into **new** output
directories outside the checkout:

```sh
python3 platform/mac-film-playback-audit/run.py run controls /path/to/new-controls-report
python3 platform/mac-film-playback-audit/run.py run full /path/to/new-full-report
```

Before opening the audit player, the runner executes the real coordinator's
offline source-audio checks, including the fade, end, replay and paused-seek
cases; if they fail, no audit player is launched. The runner then starts only
the temporary audit app's executable. It
uses muted output by default, opens its own normal window, and closes that
window and stops its audio on completion. A timeout or interruption terminates
only the child process it started. `--audible` explicitly enables this test
player's audio output; the harness never changes system volume. `--first-presentation-gate` explicitly selects the experimental opening-frame gate; every zero timestamp still fails the audit. A full run is
uninterrupted and can take about six minutes plus setup and drain time. Closing,
obscuring or interacting with its window may make the check fail. No existing
player window is searched for, closed or replaced.

Optional source features can be selected explicitly. They do not become default
playback behavior:

```sh
python3 platform/mac-film-playback-audit/run.py run full /path/to/new-source-report \
  --source-dir /path/to/verified-raster-build --extended-glass --facades --lights --city-motion --director
```

`--source-dir` selects the supplied original raster library and requests source
city and glass; `--extended-glass` requests the additional police cabin, canopy and crystal passes, verified in the sampled status at 86, 250 and 350 seconds. `--facades`, `--lights` and `--city-motion` request their
respective partial passes.
`--director` enables the source live-scene director. `--ray-dir` additionally
builds and requests the experimental partial source ray path and implies the
live-scene director; it requires a raster directory as well. `--path-level`
selects an existing partial diffuse path mode (1, 2 or 3) and requires `--ray-dir`.
High requires an observed four-path GPU marker; lower levels can confirm only
a command completion, not individual path execution. Source/ray shader
files are hashed before and after the run. Requested source passes, façade,
lights, city motion or a GPU-completed partial ray command must be observed in the full
trace or the report fails. Those statuses are not proof of complete geometry,
image quality, ANE execution, full-scene path tracing or whole-film feature parity.

The full scenario records each submitted drawable's source film/timeline and
monotonic stream sample, dimensions, Metal GPU completion and GPU time, and the
actual `MTLDrawable.presentedTime` callback. It samples the default output
device ID and nominal sample rate, the source node's reported downstream
presentation latency, the coordinator's timing-valid state, source and
estimated film heads, audio underruns/decoder failures, visibility, and selected
technology status strings. An explicit source/ray configuration is recorded in
`provenance.json`; it is not inferred from a hardware probe. The controls
scenario invokes this separate player's actual control methods and requires
presented-frame receipts for a paused seek, resume, end frame, replay and loop
wrap. It also checks the source and song heads hold during pause and shows
`Play Again` at the end. It does not synthesize physical keyboard events or
measure live audio samples.

A full report fails if the run is incomplete, the first valid presented film
frame is later than 0.5 seconds, the presented timeline is non-monotonic or
changes sequence, the final 6:00 state is not presented, the window loses its
reported visibility, the audio device changes or its timing is invalid, an
underrun/decoder failure occurs, a drawable/GPU callback is missing or fails,
a presentation timestamp is zero/invalid, or the drawable exceeds 2560×1440.
It also fails if fewer than 99% of frames or sampled times have a valid audio
presentation estimate. The uninterrupted segment must last 350–370 seconds,
its observed cadence must be at least 59 fps, presentation intervals must have
p95 ≤20 ms and p99 ≤33.4 ms with no gap over 100 ms, and GPU p95 must be
≤16.67 ms. These are explicit operational tolerances around a 60 fps target,
not a claim of a perfect 60 fps. The report records the actual drawable sizes;
a lower-resolution run is not a 1440p performance result.

The controls report requires each named action to complete and at least three
presented drawables, the same device/visibility and audio-error guards, valid
GPU timings, and the 1440p ceiling. It does **not** apply full-run cadence
thresholds to intentional seeks and pauses. Individual step and overall
timeouts are reported as failures. Raw `trace.json`, compact `report.json`,
`provenance.json`, `build.log`, `audio-offline.log` and `player.log` are retained in the chosen
report directory. Interrupted, invalidated or failed runs get a failure file;
they are never promoted to a passing report. Source or HEAD changes detected at the checks after build, before playback or
after playback invalidate the run; edits made and reverted between checks may
escape detection. No source video, soundtrack or full PCM copy is
created by the harness.

A threshold PASS means only that the instrumented run met these checks under
its observed conditions. The report explicitly leaves performance qualification
unverified because it cannot establish the absence of competing GPU/CPU load.
Metal timestamps and the audio node's reported downstream latency are software
and device evidence, not proof of audible output or acoustic A/V sync. Live
fade level, speaker output, presentation latency to the listener, actual visual
fidelity, occlusion beyond the OS visibility signal and a human's observation
remain unverified. This does not replace Windows regressions or a full Mac
release review.

Apple references: [MTLDrawable presentation time](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime),
[Metal presented handler](https://developer.apple.com/documentation/metal/mtldrawable/addpresentedhandler(_:)),
and [AVAudioNode output presentation latency](https://developer.apple.com/documentation/avfaudio/avaudionode/outputpresentationlatency).
