# Startup presentation investigation

The observed full-film and controls audits failed on initial zero presentation
timestamps. [The evidence note](evidence/2026-12-08-startup.md) records the
unchanged audit results, short diagnostic comparison and limitations. A fixed
300 ms startup delay did not solve the problem and is not applied to the player.

`StartupGate.swift` is an **isolated, unconnected policy** for exploring a later
fix: hold audio/film time until a positive presentation receipt, respect a
pause requested during the wait, and never resume after cancellation. It does
not change rendering, hide any submitted frames, or alter audit thresholds. It
has not been integrated into the actual player. A positive receipt is not proof
of acoustic synchronization, image quality or that every earlier frame was
presented. Visibility changes, seeks, output-route changes, startup failures,
pre-start audio silence and actual display behavior need additional tests.

`bash platform/mac-film-startup/verify.sh` checks this state machine, tests
child-process cleanup with simulated failures and shows the probe's usage
without opening a window or using the GPU. The probe is an
explicit diagnostic:

```sh
python3 platform/mac-film-startup/probe.py --run
```

It compiles an isolated instrumented player from the current working tree,
opens only its own temporary muted window for one baseline and two 300 ms delay
controls sequences, then removes its own temporary build. `caffeinate` is
scoped to that child process; it does not make persistent power changes. The
script records HEAD, worktree status, a source hash, build/player logs and all
raw callbacks in a new `/tmp/boo-startup-evidence-*` directory. It does not run
the offline audio reference or generate a qualified playback report. Do not run
it during another GPU timing test. Source/render settings are not reduced.
