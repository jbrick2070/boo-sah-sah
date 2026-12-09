# Diffuse path loop variants on the M6

On 2026-12-09 the offscreen comparison ran the original High path shader at
154 and 250 seconds, with 16 consecutive 60 Hz samples per shot at each of
640 × 360 and 2560 × 1440. Each original and candidate pair consumed the
same exact TLAS and live inputs. The four-path GPU marker was present in
every measured command. An original/original repeat was byte-identical for
all 128 samples across both experiments. These measurements time GPU
commands in the instrumented offscreen graph.

The **unrolled** variant specializes the existing loop bound to four and
requests four-way unrolling. The graph selected it only for the verified High
recipe. The **outlined** variant puts one unchanged translated diffuse sample
in a non-inlined helper. Both retain the original ray queries, directions,
random seeds, accumulation order, materials, shader outputs and resolution.
The low-path controls used the original shader.

| Variant | Film time | Original GPU p50 / p95 | Variant GPU p50 / p95 |
| --- | ---: | ---: | ---: |
| Unrolled | 154 s | 178.25 / 180.86 ms | 179.57 / 182.93 ms |
| Unrolled | 250 s | 133.95 / 136.64 ms | 134.32 / 137.35 ms |
| Outlined | 154 s | 177.99 / 183.04 ms | 182.72 / 195.51 ms |
| Outlined | 250 s | 134.71 / 138.02 ms | 140.50 / 145.82 ms |

The table is for 1440p. All 64 final BGRA frames for each variant matched
their original byte for byte. The five captured ray attachments also matched
at the first measured 360p frame in both shots for each variant. Details are
in the [summary](summary.json) and [per-frame comparisons](frames.csv).
Both variants were slower at 1440p in these paired runs, so the player
continues to use its original shader. This evidence covers two short moving
windows on authored surfaces and does not qualify presentation, the entire
film, or full-quality 60 fps.

Reproduce from the repository root with the [ray profile inputs](../../README.md):

```sh
P=platform/mac-film-ray-profile
bash "$P/get-ray-spv.sh" "$TRANSLATION" "$RAY"
python3 "$P/path-loop.py" "$TRANSLATION/PSRay.metal" "$VARIANT" unroll
bash "$P/run.sh" identity "$RAY" "$RASTER" "$HISTORY" "$RUN" "$VARIANT/variant.metallib"
```

Run again with fresh output folders and `outline` to compare the second
variant. No application window is required.
