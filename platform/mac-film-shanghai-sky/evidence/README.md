# Shanghai sky comparison at 86 seconds

The Windows Family raster image was captured on the RTX 5080 from
`D:\boo-sah-sah\mac-port-regression-20261208` using
`Release\boo_integration_tests.exe --film-captures --film-capture-seconds 86 --no-activate --capture-dir build\mac_shanghai_86_capture`.
The test reported native 1440p capture and passed repeat and clean-feed checks;
exact executable and source provenance were not re-established. The original
`build\mac_shanghai_86_capture\film_family_86s_raster.png` was transferred
via SCP on the direct wired link using strict host-key checking. Its SHA-256,
before resizing, was
`9e631508f2610946f5c7fbe7c4104267a423c1ddcdf98f00f27f67029cee359f`.
`windows-86.png` was resized to 640×360 using macOS `sips`.

The Mac images came from a temporary copy of the full graph, rendering at
640×360 with codec off and other experimental graph features active. The copy
added a `PSShanghaiSky` branch for 82–90 seconds before the neutral fallback.
The source copy, comparison entry point and build commands are documented by
`graph-eval.patch`, `graph-eval.swift` and `graph-eval.sh`; they were not
applied to the shared graph or player. The script is specific to this Mac's
checkout path and temporary directory and may require adjustment as the shared
graph evolves. To repeat from the same graph version:

```sh
mkdir -p /tmp/boo-shanghai-eval
cp platform/mac-film-integration/FilmPipeline.swift /tmp/boo-shanghai-eval/
(cd /tmp/boo-shanghai-eval && patch -p0 < "$OLDPWD/platform/mac-film-shanghai-sky/evidence/graph-eval.patch")
cp platform/mac-film-shanghai-sky/evidence/graph-eval.swift /tmp/boo-shanghai-eval/main.swift
bash platform/mac-film-shanghai-sky/evidence/graph-eval.sh
```

Compare the retained images with:

```sh
swift platform/mac-film-sanctuary/compare.swift \
  platform/mac-film-shanghai-sky/evidence/windows-86.png \
  platform/mac-film-shanghai-sky/evidence/mac-neutral-86.png \
  platform/mac-film-shanghai-sky/evidence/mac-sky-86.png
```

Whole-frame 8-bit sRGB RGB MAE changed from 27.330 to 19.498; the helper's
upper-left visual sky region changed from 30.937 to 9.847. This is one
resized Windows frame and one lower-resolution Mac frame, not a controlled HDR
or perceptual study. Building illumination, atmospheric effects and scene
objects differ. There was no onscreen playback or sustained timing test.

The Shanghai sky is now integrated into the shared experimental graph. The
retained images and temporary-copy script above document the earlier isolated
evaluation. Run `bash platform/mac-film-integration/verify.sh /tmp/boo-shanghai.png`
for the current graph; its `.shanghai.png` and `.shanghai-neutral.png` outputs
reproduce the same 86-second whole-frame MAE values on this M6.
