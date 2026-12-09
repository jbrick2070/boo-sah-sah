# Opt-in player gate: short verification

The opt-in `BOO_FIRST_PRESENT_GATE=1` was tested in a temporary instrumented
copy of the current player at HEAD `c068ee646e9f69689652cdf7f3abd2fca3a617be`
with uncommitted gate work. The generated main SHA-256 was
`796a08c8abe7f56534cebe1e578a52eae6389a682f199882e15a9ead1ca40f2b`.
The player used the default graph and muted output. All startup drawables were
retained; no strict-audit threshold was changed.

In `/tmp/boo-first-present-f8j_w058`, normal start, pre-start pause, pre-start
seek and pause-plus-seek reached `controls_complete`. Before the first positive
presentation the submitted opening frames and film/soundtrack heads were zero
and the audio engine was stopped. The normal, pause and seek runs each recorded
zero timestamps for drawable IDs 0 and 1; pause-plus-seek recorded IDs 0–2.
All callbacks and GPU completions for those four runs were retained. Closing
before first presentation kept the engine stopped and recorded one zero-time
callback; the expected trace finish is `failed` because the test window closed.
An unexpected 45-second seek was also recorded in that cancellation run, but
it did not start audio or prevent cancellation.

The first pause-then-close run was **not successful**: it recorded an unscripted
45-second seek and resume before its planned close, then failed its hold check;
three callbacks were pending when that failed trace was written. This evidence
is retained as `trace-5-gate-pause-cancel.json` in that directory. Neither
other agent reported sending UI input, and its cause is unknown. It must not be
counted as a passing cancellation test.

A separate single-scenario rerun at `/tmp/boo-first-present-2cspwak6` preserved
pause through the first positive receipt, then closed with audio still stopped.
All 25 callbacks and GPU completions were recorded; IDs 0 and 1 had zero
presentation times. The `failed` audit finish is expected for an intentionally
closed test window, while the diagnostic's cancellation assertions passed.
Its trace SHA-256 is
`939f66992688ddf466222c1aa4aecd4bbf75590684626e06d7ea59b6bcccc1dd`.
This rerun does not erase the earlier anomalous failure.

`verify-audio.sh` separately tested the real coordinator in offline mode:
the stopped engine held both positions at zero, the first 512 FLAC samples
matched a direct file reference, a pre-start film seek kept the song start, and
stop-before-start succeeded. A temporary 362.6 MiB self-contained local package
passed ad-hoc signature verification and seven offscreen bundled frames; the
package was removed. None of these tests prove audible playback, a six-minute
gated run, hidden-window behavior, or output-route recovery. The strict analyzer
still reports zero presentation callbacks as failures; a diagnostic trace also
fails its offline-reference criterion because the diagnostic did not claim to
have run that reference. The earlier six-minute and controls reports are
unchanged.
