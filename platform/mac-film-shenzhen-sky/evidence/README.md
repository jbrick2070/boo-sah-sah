# Shenzhen sky comparison at 250 seconds

The Windows Family raster image was captured on the RTX 5080 using the film
capture integration test from `D:\boo-sah-sah\mac-port-regression-20261208`
using `Release\boo_integration_tests.exe --film-captures --film-capture-seconds 250 --no-activate --capture-dir build\mac_shenzhen_250_capture`.
The original file was `build\mac_shenzhen_250_capture\film_family_250s_raster.png`.
The test reported native 1440p capture and passed its repeat and clean-feed checks. Exact executable and source provenance was not
re-established. It was transferred using SCP on the direct wired link with
strict host-key checking. Its original PNG SHA-256 before resizing was
`6e3f2a27931a04e31a69f36b22fd35d626ec350305f44e27683edff619516d75`.
`windows-250.png` is that file resized to 640×360 using macOS `sips`.

The Mac images are from `bash platform/mac-film-integration/verify.sh
/tmp/boo-shenzhen-sky.png` with the 640×360 graph rendering, once with the
neutral fallback and once with the source-derived sky. Shader codec was off;
other experimental features in the graph remained active. The test compares
the two graph modes directly and reported 72,782 differing final pixels.

Reproduce the image comparison with:

```sh
swift platform/mac-film-sanctuary/compare.swift \
  platform/mac-film-shenzhen-sky/evidence/windows-250.png \
  platform/mac-film-shenzhen-sky/evidence/mac-neutral-250.png \
  platform/mac-film-shenzhen-sky/evidence/mac-sky-250.png
```

Measured whole-frame 8-bit sRGB RGB MAE changed from 40.948 to 31.316;
the comparison helper's upper-left region changed from 81.346 to 29.072.
That region includes buildings as well as sky. This is one resized Windows
image and one lower-resolution Mac frame, not a controlled HDR or perceptual
study and not proof of film parity. Windows has substantially richer building
illumination, water reflections, aircraft materials and lighting. No actual
playback or sustained timing was measured in this comparison.
