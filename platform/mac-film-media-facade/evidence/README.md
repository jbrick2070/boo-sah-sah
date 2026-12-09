# Original media façade offscreen evidence

On the M6, a same-binary on/off pair used source opaque, city and glass, source wetness-v2, SIREN caustics, a scripted fresh-seek director, analytical audio and no codec. Only the media façade setting changed. A later capture of the final working-tree implementation matched all seven façade-on image hashes from that pair. The retained Windows references were captured at 1440p and downsampled to 640×360; exact binary provenance and capture settings were not re-established. RGB differences are triage signals, not perceptual scores or proof of parity. No frame timing was measured.

| Seconds | Façades off RGB MAE | Façades on RGB MAE | Mac frame |
|---:|---:|---:|:---|
| 86 | 15.552 | 15.000 | changed |
| 105 | 8.218 | 8.218 | byte-identical |
| 148 | 10.677 | 10.677 | byte-identical |
| 154 | 10.567 | 10.567 | byte-identical |
| 175 | 5.947 | 5.947 | byte-identical |
| 196 | 6.486 | 6.486 | byte-identical |
| 250 | 16.827 | 16.336 | changed |

[250s on image](on-250.png) · [On metrics](on-metrics.json) · [Off metrics](off-metrics.json) · [On metadata](on-capture.json) · [Off metadata](off-capture.json). The shader library was supplied as a prebuilt artifact; source correspondence was not independently attested by this capture. The on metadata records four Shanghai and six Shenzhen façade packets. The default comparison workflow keeps façades off for a stable baseline.

The final capture used HEAD `2b970637edbcc85eaa2e3c77cdb326845b252c79` plus the following working-tree source files. Their hashes identify the actual renderer inputs:

- `platform/mac-film-media-facade/FacadePass.hpp`: `4fda52df9ceb07415f8ab5479c5f17483d5826c78d78a8a4b87e2e36f58e93c8`
- `platform/mac-film-media-facade/FacadePass.inc`: `e4d8f5ef8fa24203045a454c3cc68c29aa2c2eae94a806e15353aa4fcd4fa560`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.h`: `741c4f5fe3a1d24ce94c059f3e6db104cf8af6a9ead77c7f2d72ba6f9cf72e15`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.mm`: `09a61775f3337df85c13cdc955ca0c3d452ef3bb4267000e3d82c69ea711b4d5`
- `platform/mac-film-integration/FilmPipeline.swift`: `d85f584ac8cc9f7fe185fc2379f67fb9abb3195436f6b3bb0232ac049a91b4f3`
- `platform/mac-film-comparison/source-capture/main.swift`: `f2f7c819e62caafb99c52624d89ec005b63f56060eae33725734e37ea72881b5`
- `platform/mac-film-comparison/source-capture/build-and-capture.sh`: `863d97c08bf126a84c3b12d5020cf704a5db979b296d124735d539a033ada8b4`
