# Startup presentation-order investigation, 2026-12-08

**Result: unresolved.** Every tested approach still produced at least one
zero `presentedTime`, which remains a failure under the strict playback audit.
No production default, audit threshold, graphics option, or renderer was
changed. The first-actual-presentation audio guard remains opt-in.

On the active M6 mini, an isolated build of the real player at commit
`936f8ee4e50fb7a4d314269d06b6ba90864b16ed` ran the normal control scenario
with `BOO_FIRST_PRESENT_GATE=1`; the soundtrack was silent and film time held
at zero until a positive opening-frame callback. Full source, texture and
quality settings were unchanged. The separate temporary windows were closed,
and no user player was replaced. The display was held awake only for each
child process. The checkout had untracked ray-profile files and the temporary
order-probe scripts; see retained provenance below. This is a diagnostic,
not a clean-HEAD release audit.

| Temporary startup treatment | Run 1 zero callback IDs | Run 2 zero callback IDs | Control and callback completion |
| --- | --- | --- | --- |
| Baseline | 0, 1 | 0, 1, 2 | Both complete |
| One startup drawable in flight | 0, 1 | 0, 1 | Both complete |
| Wait for visible, stable-size window and 10 window display-link ticks | 0 | 0 | Both complete |
| Display-link readiness plus one drawable in flight | 0 | 0 | Both complete |
| Disable window animation | 0, 1 | 0 | First control run timed out; second complete |

All eight baseline/serial/readiness/combined control runs reported all
callbacks and completed GPU work, and all successful gate releases were on
frame zero with audio stopped. These are small samples and do not establish
that any intervention is reliable. Display-link ticks indicate the window is
on a display, not that a drawable has presented. The animation run that timed
out in its loop control has three outstanding callbacks at trace close (IDs
583–585); retain it as an invalid control run and do not infer a causal
relationship to the animation setting. The aggregate diagnostic exits with
failure because of this anomalous run. The second animation run completed,
but still had a zero timestamp. In no run did the zero-timestamp observations
satisfy the strict audit.

Apple documents that a [zero presented time](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)
means a drawable has not been presented or its associated frame was dropped;
it does not establish which happened in these runs. The documented
[window display link](https://developer.apple.com/documentation/appkit/nswindow/displaylink%28target%3Aselector%3A%29)
provides display-synchronized callbacks only while the window is on a display;
it does not promise drawable readiness. These experiments do not establish the
underlying cause or solve startup drops. No playback performance, visible
quality parity, audible synchronization, or complete-film release claim follows.

Reproduce only with the GPU and display free: `python3
platform/mac-film-startup/order_probe.py --run`. It builds and cleans a
separate app; invoke without arguments for help. Optional `--run serial` (or
`baseline`, `ready`, `combined`, `animation`) runs a single scenario. The
strict audit is not run by this helper; all raw callbacks remain in its trace,
and the per-run assessments explicitly mark zero timestamps. The CPU-only
instrumentation check is `python3 platform/mac-film-startup/test_order.py`.

Raw logs, frame callbacks, events, generated-source SHA-256 and dirty-tree
provenance are retained in `/tmp/boo-startup-order-9aga_fh5`. The generated
source SHA-256 was `9db4b8181a08243cb0c24cad5a211adbbfe6ecb0632d938e26a3ad321574aec1`.
Temporary filesystem evidence may be removed by system cleanup; this compact
record is intended to survive that cleanup.
