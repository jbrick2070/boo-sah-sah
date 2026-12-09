# Source wetness-v2 offscreen comparison

Windows enables the original shader's wetness-v2 bit in ordinary non-Lite, non-orbital raster views without a debug AOV. It changes water and wet material shading and procedural building-window clustering. The experimental source graph now supplies that bit consistently to the source opaque, source city (including cached city) and source glass draws; its existing resource validation and camera guard remain in effect. Direct renderer fixtures retain their prior default. `BOO_ORIGINAL_WETNESS=0` disables the graph branch for diagnosis. The normal player path has no source shader overlay unless explicitly selected.

The M6 captured a seven-cue off/on pair using the same GPU executable and inputs, differing only in that setting. Source city and glass, neural SIREN, scripted fresh-seek director, analytical audio and 640×360 offscreen output were used. Baseline Windows references are downsampled from 1440p and their exact executable provenance and other settings are not fully matched. These RGB mean absolute errors are triage signals, not perceptual scores or proof of parity. No frame-time claim is made.

| Seconds | Off | On |
|---:|---:|---:|
| 86 | 15.642 | 15.552 |
| 105 | 9.034 | 8.218 |
| 148 | 11.971 | 10.677 |
| 154 | 11.444 | 10.567 |
| 175 | 6.178 | 5.947 |
| 196 | 7.482 | 6.486 |
| 250 | 20.263 | 16.827 |

[250-second on image](on-250.png). [On metrics](on-metrics.json) · [Off metrics](off-metrics.json) · [On metadata](on-capture.json) · [Off metadata](off-capture.json). The shader library was supplied as a prebuilt artifact; source correspondence was not independently attested by this capture.

The graph integration verifier tested on/off change, Lite output equal to the off control, source glass, exact cached-vs-uncached city output, shared-camera seeks, and post-draw fallback restoration. Run with a validated original shader batch directory:

```sh
BOO_TEST_ORIGINAL_OPAQUE_DIR=<shader-build> BOO_TEST_ORIGINAL_CITY_DIR=<shader-build> BOO_TEST_ORIGINAL_LIVE_DIR=<shader-build> bash platform/mac-film-integration/verify.sh
```

Capture revision `c36f5ca7275d8156e27a587bbce38eff31fe887e` was HEAD with these uncommitted source files. Hashes identify the actual working-tree inputs:

- `platform/mac-film-integration/FilmPipeline.swift`: `22fede3c25a9a15b619a88b0d82dee344e549f1f356121f06c70bcb276db9431`
- `platform/mac-film-integration/main.swift`: `56d88e48537de815e7b83d9d80b7bd4c7da666ed490e5706125244ce25226503`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.h`: `5d46bcbbb0ba3c9eeedbe1ebbf7009ac90b247c2e567fefb3cf5d2fde1d64ff5`
- `platform/mac-film-original-graph/OriginalOpaqueRenderer.mm`: `b97dfb9be574c8752ce5156ce8dd39b8d40d4b0b373a56db18ec3f842006c18f`
- `platform/mac-film-city-cache/CachedRenderer.inc`: `26817e97c1941e9e3a9ce9aac85900333859219c38af8ae176a440d75f4e39d1`
- `platform/mac-film-comparison/source-capture/main.swift`: `f077c295e25559b6eab416764446f6043d2d4757cf9b276ab4548dd520620fa4`
- `platform/mac-film-comparison/source-capture/build-and-capture.sh`: `d2578840f5704c732d74bfeddd6617f3df745fceb22d7d8554451c0984613c33`
