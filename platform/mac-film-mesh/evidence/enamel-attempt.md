# Sanctuary enamel experiment, 175 seconds

An exploratory material-20 branch applied the separately tested
`mac-film-material-finish` cathedral finish to parts 210–215, with partial
source-derived night sky, environment-map and spot lighting using fixed neutral
director values. Clearcoat, subsurface and sharp procedural-sky specular were
not integrated. The experimental branch was removed from the renderer after
comparison; the existing appearance remains the default.

`mac_175_enamel_attempt_640.png` is the resulting 640×360 offscreen graph
capture. Comparing it to the existing Windows raster capture, against the
previous Mac graph capture, gives whole-frame RGB MAE 28.665 → 34.346 and RMSE
41.339 → 46.295 in 8-bit sRGB code values. The altered columns are visibly
blue but too dark in this comparison. This single-frame score does not isolate
all material differences: the two graphics paths also differ in lighting,
geometry and other effects. Windows capture provenance and further caveats are
in `../../mac-film-sanctuary/evidence/README.md`.

```sh
xcrun swift platform/mac-film-orchid-glass/compare.swift \
  platform/mac-film-sanctuary/evidence/windows_175_raster_640.png \
  platform/mac-film-orchid-glass/evidence/mac_175_refracted_640.png \
  platform/mac-film-mesh/evidence/mac_175_enamel_attempt_640.png
```

The attempted shader's isolated mesh and full graph functional checks passed;
those checks establish that the pixels changed, not that the result matched the
film. A productive next step is to port and validate the full original material
lighting inputs and energy terms against controlled source-formula references,
then compare multiple frames, instead of tuning the partial approximation to a
single screenshot. The rejected experiment is retained as `enamel-attempt.patch` for investigation; it is not applied to the renderer.
