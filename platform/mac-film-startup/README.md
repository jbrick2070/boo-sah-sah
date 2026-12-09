# First-presentation startup gate

The original six-minute and controls audits failed on initial zero presentation
timestamps. [The first investigation](evidence/2026-12-08-startup.md) records
the unchanged results and shows that a 300 ms delay did not solve them. An
[isolated first-presentation experiment](evidence/2026-12-08-first-present.md)
held the opening content through the first positive Metal presentation while
still recording the initial zero callbacks. Its short tests did not make the
strict audit pass.

A [separate opt-in player check](evidence/2026-12-08-production-gate.md) records
short production-code diagnostics, including an interrupted cancellation run
and its passing rerun.

The experimental player now includes this behavior behind the explicit
`BOO_FIRST_PRESENT_GATE=1` environment option. It remains **off by default**.
When selected, the player holds the film at frame zero and does not start the
audio engine until a positive presentation callback. A pause requested before
that callback is retained; a seek is deferred until after the opening frame,
with the latest request winning. Closing the window cancels the gate. Audio
startup failures stop playback and appear in the player status. This uses the
existing 60 fps target and render configuration and does not hide, ignore or
reclassify any drawable callbacks. It is not a fix for the unresolved zero
presentation timestamps.

`bash platform/mac-film-startup/verify.sh` checks the gate state machine,
deferred seek, process cleanup and fail-closed instrumentation without opening
a window or using the GPU. A separate live diagnostic can be run only when GPU
measurements are idle:

```sh
python3 platform/mac-film-startup/gate_probe.py --run
```

`bash platform/mac-film-startup/verify-audio.sh` checks the stopped engine,
first soundtrack samples, pre-start seek and stop-before-start in offline audio
mode; it does not open a window or send sound to an output device.

The live diagnostic compiles an isolated instrumented copy of the player and opens only its own
muted temporary windows for startup, pre-start pause, seek, pause-plus-seek and
cancellation scenarios. It records **all** drawable callbacks, creates no passing
release report and does not run the offline audio reference. Its scoped
`caffeinate` ends with its own child process; it makes no persistent power
changes. Traces, source hash, HEAD, worktree status and logs go to a new
`/tmp/boo-first-present-*` directory. The older `probe.py --run` reproduces the
300 ms comparison and is likewise a diagnostic, not an audit.

The playback-audit runner can explicitly select the option with
`--first-presentation-gate`; its existing zero-timestamp rule still applies.
Neither the short experiment nor this opt-in integration establishes six-minute
reliability, audible timing, all pre-start interactions, hidden-window behavior,
output-device recovery, or visual quality. In particular, this gate intentionally
waits while no frame can be presented, so a hidden or disconnected display can
prevent playback from starting. Those behaviors must be reviewed before changing
the default.

[The present-ordering probe](evidence/2026-12-08-presentation-order.md)
also supports comparing the usual presentation path with an opening-only Core
Animation transaction. To run three interleaved trials of each treatment,
including a transaction variant that first waits for the visible window:

```sh
python3 platform/mac-film-startup/order_probe.py --run compare-transactions
```

This uses a temporary muted player and retains all submitted drawable
callbacks. The [locked-display attempt](evidence/2026-12-08-locked-display.md)
provides no transaction result. The runner skips launches when the Mac
explicitly reports a locked screen.

The [visible-display retest](evidence/2026-12-09-transaction-retest.md)
completed all nine trials. Every treatment still produced initial
zero timestamps.
