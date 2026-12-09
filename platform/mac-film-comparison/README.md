# Film frame comparison

This workflow compares seven existing Windows reference frames against a fresh offscreen Mac graph capture, an opt-in source-shader graph capture, or older retained Mac captures. It makes no network connection to the PC and does not open or control the player. The reference paths and their individual provenance notes are in `manifest.json`.

```sh
# Functional GPU rendering using the committed Mac graph; creates a new output directory.
bash platform/mac-film-comparison/run.sh fresh /tmp/boo-film-fresh

# Opt in to the original opaque, city and glass shader passes. Supply a prebuilt
# raster.metallib and metal-bindings.json from the shader-batch workflow.
bash platform/mac-film-comparison/run.sh source /tmp/boo-film-source /path/to/shader-batch/build

# Reuse historical evidence only; no GPU capture. These images span different builds.
bash platform/mac-film-comparison/run.sh historical /tmp/boo-film-historical
```

Run from any directory on a Mac with Xcode command-line tools, Metal, and the repository assets and director model available. The fresh mode runs the existing full integration verifier with its ordinary offscreen graph; the optional original opaque diagnostic is explicitly disabled, and the director pilot and codec views are off. It refuses to run with dirty renderer inputs and refuses to save results if those inputs, Git HEAD, or the comparison workflow change during capture. GPU capture can contend with playback, so its results are functional evidence, not frame-time measurements. Temporary builds and frames are deleted on exit; output consists of a report, JSON metrics, and a contact sheet. Output directories must not already exist.

The `source` mode builds a separate offscreen capture executable. It requests source opaque, city and glass, including extended glass, and uses one validated director-driven camera across the participating graph paths. It intentionally forces the scripted director fallback with a fresh seek at each timestamp, uses analytical audio (no live snapshot), enables source wetness-v2 for non-Lite draws, leaves practical city lights, media façades, city motion and the city cache off, enables neural caustics where supported, and disables codec output. `capture.json` records the actual per-frame status, device, feature settings, and hashes of the supplied shader library and bindings. The supplied prebuilt artifacts are hashed before and after capture but their correspondence to source is not independently attested by this workflow. A missing source pass or mismatched shared camera fails the capture, except city is not expected at 1:26. The graph still contains fallback rendering and does not establish full-film parity. The report cannot isolate source-shader effects from changes in source revision or director state relative to older captures.

The seven times are 1:26, 1:45, 2:28, 2:34, 2:55, 3:16 and 4:10. Windows reference images were captured at 2560×1440 and resized to 640×360; Mac images are rendered directly at 640×360. Windows binary provenance, camera, antialiasing, lighting, director and effects settings are not fully matched. Differences therefore indicate where to investigate, rather than measuring visual quality or proving a renderer defect. In historical mode the recorded Git revision identifies when the report was generated, not the builds that produced the older Mac images.

`report.md` lists per-frame differences and the three highest-error nonoverlapping tiles. `metrics.json` records source paths, provenance documents and SHA-256 hashes of each input image and workflow file. Full-frame mean absolute error and root-mean-square error use the three 8-bit sRGB channels; the 95th percentile uses individual channel errors. The pixel threshold counts pixels with any channel error greater than 32. Tiles are 160×120 pixels, positioned from the top left, and their error shares refer to the frame's total absolute channel error. The contact sheet shows Windows, Mac and a 3× amplified absolute RGB difference in ascending time order; each 320×180 image is averaged from 2×2 pixels for display only. The numerical metrics use the full-size images.

The runner executes synthetic identical-image and known-difference metric checks before capture. Existing source evidence remains the authority for capture provenance.
