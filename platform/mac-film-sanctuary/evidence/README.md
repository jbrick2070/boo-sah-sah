# 175-second comparison evidence

Windows raster capture: `D:\boo-sah-sah\mac-port-regression-20261208\build\film_captures\film_family_175s_raster.png`, last modified 2026-12-08 14:10 in the Windows filesystem. The full-size file SHA-256 is `c4e739a50570783d7fa608cab6a6d7189600dba2f6513556e4fd2027844e2ee7`; it was downsampled with `sips -z 360 640` to the stored PNG. The source PC was reached only through direct wired en0 with SSH/SCP bound to Mac `10.55.0.2`, BatchMode, and strict host-key checking. The then-current Windows and Mac `assets/shaders/m2_mesh.hlsl` SHA-256 matched at `9e427b34f2282beb381f6c9aa2d70ee411734185b1e368877c8a0e5f554304c6`; the capture's exact binary provenance was not independently established.

The Mac before and after PNGs are the 175-second, 640x360 output from the experimental graph verifier immediately before and after the sanctuary background change. They include its incomplete geometry, lighting, particles and postprocessing. The baseline uses the neutral fallback; the new image uses source-derived Family night sky, cloud and spotlight-haze formulas with neutral director/tensor fallbacks. Windows raster uses its own graphics path and director state, and its source capture was 2560x1440. This is a useful single-frame comparison, not matched lighting, equal antialiasing, whole-film quality or release parity.

Run from the repository root:

```sh
xcrun swift platform/mac-film-sanctuary/compare.swift \
  platform/mac-film-sanctuary/evidence/windows_175_raster_640.png \
  platform/mac-film-sanctuary/evidence/mac_175_before_640.png \
  platform/mac-film-sanctuary/evidence/mac_175_after_640.png
```

The script converts both PNGs to 8-bit sRGB before measuring mean absolute error (MAE) and root-mean-square error (RMSE) in RGB code values. The full frame changed from 40.190 MAE / 55.236 RMSE to 32.861 / 48.134. In the upper-left visual sky region, x=0..239 and y=0..54 from the top, it changed from 56.406 / 60.569 to 3.239 / 3.898. The script's bottom-up Core Graphics buffer uses rows 305..359 for that top region. The lower-left control region did not change: 25.357 / 34.122 both times.

The Windows reference shows the delivered case, transmissive flower and richer lighting absent from the Mac image. The remaining differences are material and scene work, not evidence that the background port has completed the scene. Full-size Windows copies were removed after recording this evidence.
