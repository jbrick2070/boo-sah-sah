# Native source-effects quality and frame-time sweep

The offscreen harness runs ten moving samples across the seven original Family cues on Apple M6. It exercises two configurations at native 2560×1440 and 1920×1080. Neither configuration changes detail in response to frame time.

* **Practical** requests the source practical-light tables as well as the original rays. The current implementation preserves raster when those lights would otherwise be lost. It records that fallback.
* **Path** requests the original high diffuse-path shader, current-frame partial ray geometry, city ray shading and original spatial resolve. Practical-light tables are currently unavailable to this shader, so this configuration explicitly leaves that single option off. Absence of the four-path marker on a GPU-completed frame is recorded separately from ray encoding.

Both request original opaque and city shading, rigid city motion, façades, source glass including extended snapshots, wetness, neural SIREN caustics, particles and graph bloom/composite. They use the player's current Balanced/standard effects settings, motion scale 1, Family, no reduced flash, and the model-enabled director. The current graph does not combine every effect or certify complete Windows scene coverage. Source motion can include raster-only effects. A progressive held-image accumulator would be incorrect on moving inputs and is not requested. The separate diagnostic shadow-mask path can veto the shared source camera in its supported shots and is not added over source paths. Codec preview, optional viewer overlays, caption display, viewer controls, transport, color-managed presentation, audio output and Syphon are outside this offscreen graph.

## Method

The source synthesizer renders consecutive 800-sample stereo blocks in advance, retaining only its actual four band measurements. The graph receives the corresponding current source bands and a synthetic fresh host timestamp. It runs the same live director, camera, scene packing, tensor and rendering paths the experimental player uses. An independent visual seek starts each cue 8/60 s before its selected time. The test submits the seek, allows up to eight repeated cold preparations, then renders eight moving warm-up frames and **24 distinct measured frames**, advancing the film by 800 samples each time. The first measured frame is exactly the listed cue time. No measured frame is retried and no fallback is removed from its group. Seeking repeatedly can change director history relative to starting a six-minute playback at zero.

Only one offscreen command is submitted at a time. `gpu_ms` is the elapsed Metal GPU timestamp interval on the graph command. `cpu_encode_ms` covers the live director update and command encoding. `serial_ms` covers the same update through completed command wait. It does not model a player's overlapped execution, display link, audio/presentation synchronization or drawable queue. Status collection, image extraction, file writing, band preparation and pipeline/model initialization are outside measured intervals. Cold/seek and warm frame records are retained separately. Percentiles use nearest rank for each 24-frame group. Reported budget counts use 16.667 ms. Ordinarily other Mac services remain active even when project workers have released the GPU.

Raw BGRA bytes are SHA-256 hashed after command completion for each first measured frame. A contact sheet retains reduced images at each resolution, and selected 1440p frames are retained as native-size WebP images. Images are tagged sRGB for viewing. They are lossy visual evidence; exact hashes refer to the uncompressed render readbacks. The existing Windows stills were captured under different render settings/director inputs, are frequently already downsampled, and have individually documented provenance in [the comparison manifest](../mac-film-comparison/manifest.json). They can guide visual inspection but cannot establish pixel-identical parity.

## Reproduce

Use the verified original [raster](../mac-film-shader-batch/), [ray](../mac-film-ray-query/) and [history shader](../mac-film-history/) output directories. Reserve an uncontended GPU window before measuring. The script uses only temporary build products and does not open a player window or an audio device. Supply an empty raw-output directory.

```sh
bash platform/mac-film-quality-sweep/run.sh "$rays" "$raster" "$history" "$raw"
bash platform/mac-film-quality-sweep/compact.sh "$raw" "$evidence"
```

The report keeps all measured pass-status cases, raw-command timings, capture identifiers and compact images. Cold and warm-up timings have distinct phase labels and do not enter the measured percentiles.
