# Experimental Mac film director controller

This isolated C++/Objective-C++ controller evaluates the original shared
`ScriptedDirector`, prepares its original 16-value feature vector, and runs the
converted Madame N Core ML model on a background worker. While loading, after a
seek or reset until a new result arrives, and if loading or inference fails, it
uses the scripted director. A timeline revision prevents an older in-flight
sample from replacing the post-seek or post-reset state. A worker waits 200 ms
between predictions. On the owner thread, model controls use the same cue guard,
category hold, and interpolation as the Windows async controller.

The caller must serialize `evaluate` and `reset` on a single owner thread and
provide a compiled `.mlmodelc`. `telemetry` may be called from another thread.
Model loading and predictions do not run on the owner thread; destruction joins
the worker and can wait for an in-flight Core ML call. A Core ML request timeout
and production retry controls are not implemented. An inference sample older
than one second is discarded in favor of the scripted fallback; a test-only
stall fixture verifies that transition. This does not cancel a stalled
Core ML call. `Ready` means the model loaded, not that inference has executed;
`completed` and `hasCurrentSample` give separate evidence of actual work. The
configuration permits CPU and Neural Engine, but **does not establish which
device executed**. See `../mac-director-probe/README.md` for the converted model,
numerical comparisons, and compute-plan limitations.

Run `./platform/mac-film-director/verify.sh` from the repository root. It compiles
the checked-in model and a temporary test executable, then removes both. The
test compares the worker's controls with an independently invoked CPU Core ML
prediction, checks original smoothing and fallback, verifies cue modulation
protection after a seek, exercises reset and missing-model fallback, and checks
that actual worker inference completed. On this M6 mini the test passed. These
checks are functional; they do not measure a frame-time budget, prove a runtime
device, validate every possible input or exercise real film rendering.

The experimental player has an **opt-in limited pilot**: only the sanctuary
spotlight haze from 150–195 seconds receives three source-derived mood values.
The remainder of the renderer, including camera, mesh materials and bloom,
does not consume this director. Onscreen behavior and performance of the pilot
remain unverified, and this is not a full-film director port.

## Isolated film-timeline adapter

`FilmDirectorAdapter` loads and validates the original full-film cue sheet, maps
an owner-supplied 48 kHz film sample to the original active cue and act progress,
builds a full-film `FrameContext` with the selected edition (or the cue sheet's
authored edition), and calls the existing asynchronous director on each render
update. The worker remains bounded by its existing 200 ms delay;
the owner must not use a separate blocking inference call. An explicit seek
invalidates the neural sample before selecting that frame's output. A backward
jump larger than 100 ms also triggers seek handling for a film loop, while
small backwards presentation-clock jitter does not. Reset clears timeline and
director state. Samples outside the film are clamped to its first or last
sample; non-finite `dt` becomes zero and finite `dt` is bounded to 100 ms.

Windows normally sends the current audio engine's **live mixed RMS** to the
director and uses `computeAnalyticalAudioBands` when audio is unavailable.
The Mac coordinator now exposes a pre-volume source-block band snapshot; its
FLAC and steady synth calculations were compared to the original source, while
separate hall/reverb and overlapping synth transitions remain approximate.
The pilot accepts it only when its seek sequence matches the presented segment,
its source film position is between 100 ms behind and 500 ms ahead, and its
host timestamp is within one second of the current host time. It otherwise
uses and reports the original analytical fallback. The snapshot is a source
render block, not a measurement of sound reaching the speakers.

`FilmDirectorPilot` rejects unavailable presentation timing and waits for the
audio presentation map's requested seek sequence before accepting the new
timeline. It discards old neural state on seek, timing loss or a changed
timeline, and preserves the original neutral spotlight while waiting. These
are software timing estimates; actual speaker latency, live route changes and
onscreen switching have not been verified. The extra source-block comparison
can legitimately select analytical fallback during buffering or a transition.

`./platform/mac-film-director/verify-pilot.sh` exercises Core ML warmup and a
completed sample, seek-sequence gating, mismatched/stale band fallback and cue
protection. The graph verifier also feeds a completed Core ML sample and a
synthetic live-band block into the actual spotlight shader. The pilot neither
proves the executing Core ML device nor validates the complete film.

Run `./platform/mac-film-director/verify-adapter.sh`. It builds the original
cue parser's existing temporary CommonCrypto adaptation and exercises all
seven boundaries, progress, original analytical fallback, input validation,
cue modulation guard, loop/seek/reset, bounded worker completions, and an
offline `FilmAudioCoordinator` song-continuity/seek/pause timeline. Offline
mode has no presented-time estimate; that test deliberately supplies its
rendered audio head as a stand-in and never touches the Mac's audio output.
It checks controller behavior and actual Core ML completions, not a live-player
integration, visual result, Neural Engine execution or frame-time budget.
