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
