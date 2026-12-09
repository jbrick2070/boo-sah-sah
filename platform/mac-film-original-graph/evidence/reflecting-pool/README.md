# Taipei reflecting-pool replacement evidence

The source opt-in drew the same Taipei part 1, material 7 reflecting-pool mesh as the fallback into a shared depth buffer. A controlled offscreen test omitted only that fallback submesh; the horizontal stipple at 105 seconds receded while the source pool, city and glass remained encoded. Omitting only the surveyed basin produced byte-identical frames at all seven cues, so it was not the visible cause. The generator identifies this material as the sanctuary reflecting pool.

The baseline is the [source comparison at 70f02d8](../../../mac-film-comparison/evidence/70f02d8-source/report.md). The after image is [105 seconds](after-105.png). Both used 640×360 on Apple M6, the same prebuilt source shader and binding hashes, scripted fresh-seek director, analytical audio, neural SIREN field, source city/glass, and codec off. The source artifact is prebuilt and its source correspondence is not independently attested. Windows references were resized from 1440p; settings and binary provenance are not fully matched. Errors are triage, not perceptual scores or proof of parity. No frame-time claim is made.

| Seconds | Before RGB MAE | After RGB MAE | Mac output |
|---:|---:|---:|:---|
| 86 | 15.642 | 15.642 | byte-identical |
| 105 | 23.040 | 9.034 | changed |
| 148 | 12.117 | 11.971 | changed |
| 154 | 11.444 | 11.444 | byte-identical |
| 175 | 6.178 | 6.178 | byte-identical |
| 196 | 7.482 | 7.482 | byte-identical |
| 250 | 20.263 | 20.263 | byte-identical |

The after run used HEAD `6d6a99b39a0d984413a1eefb9d290b615e68a108` plus the working-tree changes with hashes below. The complete [capture metadata](capture.json) and [metrics](metrics.json) include shader, workflow, image and device hashes/statuses. The normal player path does not select this source overlay by default.

```sh
BOO_TEST_ORIGINAL_OPAQUE_DIR=<shader-build> BOO_TEST_ORIGINAL_LIVE_DIR=<shader-build> bash platform/mac-film-integration/verify.sh
```

The GPU-completed integration suite exercised source/fallback cue boundaries, shared-camera seeks, a post-draw pool failure and byte-identical neutral fallback restoration, a subsequent successful recovery, source glass, and other fallback paths. Functional evidence only; normal source encoding status alone is not a GPU completion claim.

- `platform/mac-film-integration/FilmPipeline.swift`: `8b31c6aa2c5b8b567db52542815d42d43a69717d1f0332f82471f777a2e0b09b`
- `platform/mac-film-integration/main.swift`: `f72081532e532352c2a5575437d7210563004a39c74ac40ffa4dcc32a6f931d2`
- `platform/mac-film-mesh/FilmMeshRenderer.h`: `6e8dd9dca3168df61f606fc8d8c739e7dbd60c53544f6ab9a0b7737c51b4ff27`
- `platform/mac-film-mesh/FilmMeshRenderer.mm`: `65f491eef69519b4ee0604f7890d2f3efac730ed3e9fe2f1293cfaf5adebc3e1`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.h`: `e472a1f367f05505c03ed40ce7490c1580aea023551a7114001ceb9c9d93278f`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.mm`: `ccbe50818356896e0b135e7f51fd2981ee3867132eb9f4a6c2c69d89e0adb519`
