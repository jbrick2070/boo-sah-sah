# Source practical-light probe

This was a private copied renderer, not a player or graph integration. The same M6 offscreen executable drew seven cues with source shader, wetness-v2, SIREN tensor, source city/glass and the same 128 original practical lights and 3,084 grid words bound in both runs. Only source Scene bit 23 changed. The captured director used scripted fresh-seek fallback and analytical audio; codec was off. The controlled renderer copy SHA-256 was `a5006aa8a7378fd1065cf8a660cd7c19078d1e9464eaeeaeef85985a36ffaac0`; recorded source HEAD was `86b75f052b4df0ba1a62359f462ae6d84f77dacd`. The prebuilt shader artifact and workflow hashes are in capture/metrics metadata; source correspondence was not independently attested.

| Seconds | Lights off RGB MAE | Lights on RGB MAE |
|---:|---:|---:|
| 86 | 15.552 | 15.637 |
| 105 | 8.218 | 8.217 |
| 148 | 10.677 | 10.684 |
| 154 | 10.567 | 10.570 |
| 175 | 5.947 | 5.947 |
| 196 | 6.486 | 6.500 |
| 250 | 16.827 | 17.050 |

[250s lights-on image](on-250.png) · [on metrics](on-metrics.json) · [off metrics](off-metrics.json) · [on metadata](on-capture.json) · [off metadata](off-capture.json).

The Windows references were captured at 1440p then downsampled; exact source binary and rendering settings were not re-established. The small regression in pixel error at 250s is a result, not evidence of improved image quality or a reason to claim parity. Ordinary Windows non-Lite raster enables practical lights, but this experiment does not establish the reference used those settings. No frame timing was measured.

The actual experimental graph was subsequently captured with practical lights enabled. Each of its seven images was byte-identical to the lights-on private-renderer probe above. Its [capture metadata](final-capture.json) and [metrics](final-metrics.json) record the enabled status and image hashes. The capture had HEAD `f82dbe860a6e86604e4a9bd9c27dd582b9cd1802` plus the working-tree files identified below. The ordinary graph continues to leave this optional path off.

- `platform/mac-film-practical-lights/PracticalLights.hpp`: `d923a01448077862cbd62e1c961d18e416707d2952dd050679af2a407308a64f`
- `platform/mac-film-practical-lights/PracticalLights.inc`: `f75fd58277025a664d604f3969fbcc2b683947174f2e856ce6fac188082dbc8c`
- `platform/mac-film-practical-lights/MetalLights.hpp`: `0b4f2bd2394aaab8db9898e0f5389ce250b668b9501881a74da08aafb5999d15`
- `platform/mac-film-practical-lights/MetalLights.inc`: `85d87a562bc0162f444a9203f2b066728e08b3774ab7e0b1f45aafc82c2c50eb`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.h`: `d9710342376dc911d4ccf2ef3da5b861c689fcec3aa7e21e382af4915d1e3407`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.mm`: `51a53409eb94f15125b1c4860cd20582ca2dcda24e491d3bac1499a367983248`
- `platform/mac-film-city-cache/CachedRenderer.inc`: `916ad38e7ccc03f4b712896f4cd994e8d4c3e589e3d629b445b6d31c006b95d1`
- `platform/mac-film-integration/FilmPipeline.swift`: `7265f8fff07bcc9ccaa3cc9a0dafcbf501e494121995f2d8f50a1db916d38a83`
- `platform/mac-film-comparison/source-capture/main.swift`: `3b5d22431ad50a9623318346787dc07a40cba724aab1c429cd84a9a4aa413b2d`
- `platform/mac-film-comparison/source-capture/build-and-capture.sh`: `bfb2392632011ec3a36ed12476a5489a6346a14924aaf2055c86ad2181917281`
