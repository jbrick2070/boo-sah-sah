# Headless first-use glass pipeline compilation

On the M6 mini, four new fragment symbols reproduced the roughly 0.6-second
first-use compile. Each temporary library used the verified translated
`PSGlass` source with only the entry point renamed. The probe used the original
vertex function and the glass renderer's original color and depth formats.
No shared compiler cache was cleared. Each timing used a fresh process, and
the second and third calls for each symbol reused that symbol's library.

| First request | API return | Pipeline ready |
| --- | ---: | ---: |
| Asynchronous, symbol 1 | 2.869 ms | 666.046 ms |
| Synchronous, symbol 2 | 653.611 ms | 653.611 ms |
| Asynchronous, symbol 3 | 3.507 ms | 638.994 ms |
| Synchronous, symbol 4 | 664.552 ms | 664.552 ms |

All repeat pipeline creations completed in 1.231–1.701 ms with either API.
These observations establish that the asynchronous request returns promptly
even when this shader takes about 0.65 seconds to compile. They do not
measure render-thread stalls or presented cadence with a cold production
shader. The production glass pixels were checked independently in the
[integration tests and warm-cache playback](../../mac-film-playback-audit/evidence/2026-12-08-source-prewarm.md).
The Mac's display was locked during this headless test.

From the repository root, use the verified raster translation directory with
`PSGlass.metal` and `raster.metallib`, plus a new JSON output path:

```sh
python3 platform/mac-film-startup-gap/compile-probe.py "$RASTER" "$REPORT"
```

The [report](2026-12-08-fresh-compile.json) retains the source and library
hashes and both first-use and repeat timings. Temporary shader variants
and the timing executable are removed by the runner.
