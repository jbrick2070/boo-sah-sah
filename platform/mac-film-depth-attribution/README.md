# Isolated fallback-depth attribution

This correctness-only fixture explains which independently drawn fallback category produced the **same D32 value** as the final pre-ray graph at source-covered pixels that the source ray pass did not shade. It generates a private mirror with test-only encoder additions and a test-only category selector; it does not edit the production renderer or player. The original shader, source buffers, camera, 154-second film sample, source tensor, and pre-ray graph D32 are exported from the same run. The separately reconstructed original primary depth comes from that exact packet. Comparison refuses mismatched graph and packet D32. Categories are independently rendered at the same camera and sample; tied categories may both be counted.

The nearest-depth category is evidence of which fallback geometry blocks a source fragment, **not proof that the two geometries are duplicates**. Greater depth separations may be real foreground occlusion. Preserve glass, cutouts, generated, unresolved and all otherwise uncovered geometry. Do not relax strict ray depth equality or suppress a whole category based on this report. Any replacement needs exact source/part/material/transform coverage checks, a guarded rollback on failure and repeated matched captures across cues, camera and seek states.

With the documented [ray profile module](../mac-film-ray-profile/README.md) and its verified shader directories available, run from the repository root while the M6 GPU is free:

```sh
python3 platform/mac-film-depth-attribution/test_compare.py
bash platform/mac-film-depth-attribution/run.sh "$RAY" "$RASTER" "$HISTORY" /tmp/boo-attribution-evidence
```

The runner uses a fresh temporary directory, checks that the production fallback source did not change during preparation, compiles and renders offscreen, saves compact evidence and removes the approximately 160 MiB raw packet and temporary build on exit. It needs the existing verified source/ray/resolve outputs and a valid audio/director setup in the same workspace. The result makes no frame-time claim. See [the sample](evidence/2026-12-08-154s/README.md).

A CPU-only source inventory at 154 seconds shows that Taipei part 1 contains both source-opaque materials and cutout materials 29 and 36, so omitting the whole part cannot preserve the existing fallback. The probe uses the authored neutral camera and is only an inventory, not the live-camera pixel attribution or a completeness certificate. Run it from the repository root:

```sh
bash platform/mac-film-depth-attribution/source-inventory.sh
```

The optional per-part capture found parts 1 and 7 responsible for most of the Taipei category in a second matched sample. `part7-test.sh` exercises a CPU-only, fail-closed candidate certificate against the source and fallback geometry over multiple cues and corrupt inputs. This is evidence for future work only; it is not integrated into production and does not replace a real renderer fallback/rollback test. See [the part-level evidence](evidence/2026-12-08-154s-parts/README.md).

## One-part replacement experiment

The [M6 comparison at 360p and 1440p](evidence/2026-12-09-part7-replacement/README.md)
exercised the certificate, the actual fallback and source passes, and
recovery after an injected source failure. It recovered source ray coverage
on one confirmed duplicate and preserved coverage elsewhere in the sampled
frames. The [shared graph now uses its cached geometry check](evidence/2026-12-09-part7-production/README.md)
when an exact source-ray sample is ready.

```sh
BOO_PART7_RESOLUTION=1440 bash platform/mac-film-depth-attribution/run-replacement.sh \
  "$RAY" "$RASTER" "$HISTORY" "$REPORT"
```

Omit the resolution override to capture at 640 × 360. Each run uses a new
report directory and cleans its temporary graph. The evidence includes an
inactive cue, a corrupted certificate and an injected post-draw rollback.

The per-part capture also splits the sanctuary into eight independently
rendered parts. See [the 2:34 attribution and live iris alignment](evidence/2026-12-09-microbial-parts/README.md)
for the dynamic vane fix and the remaining static geometry.

## Windows reference for the flicker investigation

The Windows 2.4.2.0 review identified two distinct temporal artifacts.
Thin orchid geometry crossing integer depth probes caused autofocus to
jump between near and far subjects. Grazing-angle rain ripples produced
single-pixel specular sparkles. The fixes use 13 bilinear inverse-depth
probes for focus and a projected pixel footprint to filter the rain.
The Mac checkout retains the source rain filter and its translated
composite vertex shader has all 13 bilinear probes. The full-film graph
feeds the composite the current focus distance texture or scene distance
texture. The accuracy and stability of those upstream textures still
need checking in the affected Mac shots.
[Windows visual review](../../docs/HARDWARE_VALIDATION_2026-11-13.md#3-visual-review--shader-fixes)

The [Windows capture gate](../../tests/integration/film_capture_gate.hpp)
compares samples 800 audio frames apart at 48 kHz, checks finite HDR in
both, and separately requires a byte-identical repeat after seeking.
Use the same separation on the Mac. Compare consecutive frames around
the reported 2:34 and 3:17 wall transitions and the Windows focus and
rain reference shots at 2:48 and 2:56. Inspect the depth, focus, HDR and
final color for the same samples. Intentional camera motion, cue
transitions and film grain need separate attribution before a
frame-to-frame delta can identify texture flicker.
