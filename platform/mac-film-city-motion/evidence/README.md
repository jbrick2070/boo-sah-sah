# Source city-motion offscreen evidence

An isolated same-binary off/on pair used the same source opaque/city/glass,
original façades, wetness-v2, SIREN field, scripted fresh-seek director and
analytical audio. The only changed setting was source city motion. A later
capture of the actual graph with its final camera guard matched the private
on-probe image hashes for all seven frames. The retained Windows references
were captured at 1440p then downsampled to 640×360; exact binary provenance and
capture settings are not fully known. RGB errors are triage, not perceptual
scores or proof of parity. No frame-time claim is made.

| Seconds | Motion off RGB MAE | Motion on RGB MAE | Mac output |
|---:|---:|---:|:---|
| 86 | 15.000 | 15.000 | byte-identical; Shanghai vessel culled |
| 105 | 8.218 | 8.218 | byte-identical |
| 148 | 10.677 | 10.677 | byte-identical |
| 154 | 10.567 | 10.567 | byte-identical |
| 175 | 5.947 | 5.947 | byte-identical |
| 196 | 6.486 | 6.486 | byte-identical |
| 250 | 16.336 | 16.268 | changed; 90 source packets |

[250s on image](on-250.png) · [on metrics](on-metrics.json) · [off metrics](off-metrics.json) · [on metadata](on-capture.json) · [off metadata](off-capture.json). The supplied prebuilt shader artifact's source correspondence was not independently attested by this capture.

The final on capture had HEAD `6160ba6e7020c1ff6f6fa64cbf5229e3a548f075` plus these working-tree inputs:

- `platform/mac-film-city-motion/CityMotion.hpp`: `16422447603a68ad48d468b27b90a48cc071aa681907c7daab670cec72066ee5`
- `platform/mac-film-city-motion/CityMotion.inc`: `464bdedeb352fa122bb0715f625e0709f85291c34ea84c4116d8da682f497dca`
- `platform/mac-film-city-motion/MotionGpu.hpp`: `51ae79b5b41dbcaa4587d7ce7c4b91470438d34974bbb4071b93c76f36cac71d`
- `platform/mac-film-city-motion/MotionGpu.inc`: `1d13f7c10aed74d50609fa3f7d17b334ad3ea4e1abe1922bb8017be6cc70c285`
- `platform/mac-film-city-motion/MotionRenderer.inc`: `66028e9c89c51c4d44b3f3d7d97b1618dd4bf86c2269678b01aa68f895c0731a`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.h`: `9092bee0d4ceb4f3e4da7153051fe16b17773b03305f45894fdaff54a74545ef`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.mm`: `6d581a96980acd00c14c1685bbdf48add6c91b4d3a74d5fb9b4742aab556f0fb`
- `platform/mac-film-integration/FilmPipeline.swift`: `0fd9a563f9d0b6f8280f7cfdd5935456bb5f21f58c6573436c21e4b0313dec75`
- `platform/mac-film-comparison/source-capture/main.swift`: `eb189ad89c862550f16de162177a0d586032fa4894569bddd06b3c0d9fe0769e`
- `platform/mac-film-comparison/source-capture/build-and-capture.sh`: `8fbbab72fcb9e47e91f6ddcfac3c8043f16a7fe4b910f0c193ddc262f34c9e1e`
