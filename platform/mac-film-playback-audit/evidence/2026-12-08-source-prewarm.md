# Full source-raster playback after glass pipeline prewarming

On 2026-12-08 the M6 mini ran the isolated, muted six-minute instrumented
player from clean commit `7a571be412cc23116aaacfee1e21daff59fa50da`.
The run used the same source raster library and feature flags as the
[earlier full audit](2026-12-08-source-playback.md), including the opt-in
first-presentation gate. The player asynchronously prewarmed the source
glass pipeline before playback.

Among adjacent positive presentations from film 81.7 through 83.5 seconds,
the maximum observed interval went from 583.35 ms in the earlier run to
16.67 ms across 107 intervals in this run. Every callback around the
transition had a positive timestamp. The accompanying
[short transition trace](../../mac-film-startup-gap/evidence/2026-12-08-82s-gap.md)
recorded the prewarm callback and verified that the police glass itself
encoded at 82.001 seconds. These retests used a warm Metal compiler cache.
Cold-cache verification remains open.

**Strict result: FAIL.** Drawables 0 and 1 both completed on the GPU and
called their presentation handlers with a zero timestamp. Both targeted film
frame zero before the audio clock advanced. Drawable 2 was the first positive
presentation of the opening frame. The adjacent positive timestamps before
the audio clock advanced include one 50.001 ms interval, outside the
audio-clock-valid cadence measurement. Keep counting the zero callbacks
while investigating window and drawable startup sequencing.

At 1920×1080 the player submitted 21,610 drawables with successful GPU
completion and recorded 21,608 positive presentations. The audit measured
360.025 s of playback at 59.990 fps, with interval p95 and p99 of 16.667 ms,
maximum measured steady interval of 33.334 ms and GPU p95 of 14.781 ms.
The film reached the end without a reported audio underrun or decoder
failure. The offline audio reference passed. Audible playback, acoustic
A/V synchronization, 1440p full-quality performance, ray and path tracing,
and whole-film visual fidelity remain unverified by this run.

The adjacent [report and provenance](2026-12-08-source-prewarm.json) include
the original audit's measurements, source flags and raw trace checksum.
The [compressed trace](2026-12-08-source-prewarm-trace.json.gz) retains all
per-drawable evidence. The temporary player closed and the display-wake
assertion ended after the run.
