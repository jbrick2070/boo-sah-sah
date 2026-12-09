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
the worker and can wait for an in-flight Core ML call. A Core ML request timeout,
failure injection, disable/retry controls, and age-based failure detection are
not implemented. `Ready` means the model loaded, not that inference has executed;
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

This controller is **not integrated into the experimental player or render
graph**. The graph currently uses neutral director values in several places and
its cameras and materials still need the original mood inputs wired through.
Actual audio features, cue timing, lifecycle, technology status, real-time
performance, output imagery and the Neural Engine route remain to be verified
in the integrated player.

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
director and uses `computeAnalyticalAudioBands` only if its audio clock/device
is unavailable. `FilmAudioCoordinator` exposes an estimate of the presented
film sample, pause state and track selection, but **does not expose the live
mixed RMS**. Its synth/track mixing, pre-volume analysis and reverb also differ
from the Windows implementation, so deriving RMS from its final output would
not establish source equivalence. Until a matching live analyzer is integrated,
this adapter explicitly reports `AnalyticalFallback` and uses the original
analytical function. It accepts an optional validated `liveRms` only for a
future source-compatible producer; invalid or missing values fall back. This is
not currently reactive to the selected FLAC soundtrack.

For eventual integration, call the adapter only with a valid estimate from
`estimatePresentedFilmFrame`; do not substitute the render head in live mode.
The player must identify the first *presented* frame after an explicit seek and
pass `seeking=true` for that frame. The audio coordinator queues the seek, so
marking the pre-seek estimate is insufficient. That handoff, discontinuity
handling when a forward seek arrives asynchronously, and the case where
presentation timing is temporarily unavailable are not wired or verified yet.

Run `./platform/mac-film-director/verify-adapter.sh`. It builds the original
cue parser's existing temporary CommonCrypto adaptation and exercises all
seven boundaries, progress, original analytical fallback, input validation,
cue modulation guard, loop/seek/reset, bounded worker completions, and an
offline `FilmAudioCoordinator` song-continuity/seek/pause timeline. Offline
mode has no presented-time estimate; that test deliberately supplies its
rendered audio head as a stand-in and never touches the Mac's audio output.
It checks controller behavior and actual Core ML completions, not a live-player
integration, visual result, Neural Engine execution or frame-time budget.
