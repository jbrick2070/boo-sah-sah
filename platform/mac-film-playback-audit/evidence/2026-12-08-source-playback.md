# Source-raster six-minute actual-player audit

On 2026-12-08, the M6 mini ran the isolated muted instrumented player from clean
commit `df153573a1da2a66eb7c7a173f3dbc6517771021`. It requested the source
opaque, city, ordinary and extended glass, façade, practical light, city motion,
and live director routes, plus the opt-in first-presentation audio gate. It did
not request original ray or path tracing. Every selected raster route was
observed in its audit checks; these partial passes still use fallbacks and do
not prove image parity. The full settings and input hashes are recorded in the
adjacent JSON.

**Strict result: FAIL.** Three callbacks had zero presentation time (IDs 0, 1,
and 4929), and one presentation interval exceeded 100 ms. The 583.35 ms gap
was between IDs 4927 and 4928 at film 81.989–82.008 s, the first Shanghai
extended-glass cue. The next zero timestamp was at film 82.595 s. The two GPU
timings adjacent to the gap were 14.73 and 15.50 ms; these numbers do not
account for render-thread stalls or establish the cause. The source code lazily
creates the source glass pipeline and police geometry at this cue; those are
investigation candidates, not a proven diagnosis.

All 21,569 submitted drawables had callbacks and completed GPU commands;
21,566 had positive presentation times. The observed run measured 360.025 s,
59.879 fps, interval p95 16.667 ms and p99 16.667 ms, and GPU p95 14.818 ms,
at 1920×1080. It reached the six-minute end, with no reported audio underruns
or decoder failures. The offline audio reference passed; this muted test does
not establish audible output or acoustic synchronization. Other workloads cannot
be ruled out, the instrumented result is not performance qualification, and
this run is not a 1440p measurement or whole-film visual-parity verification.

The adjacent compressed raw trace preserves the per-frame evidence; build and
player logs remain at `/tmp/boo-playback-source-full-20261208` while that
temporary directory survives. The adjacent compact JSON records the trace hash
and complete generated analysis/provenance without copying soundtrack or
full-frame data. The temporary player closed and its display-wake assertion
ended after the run.
