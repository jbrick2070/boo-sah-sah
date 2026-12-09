# Optional original ray shader in the player

Use the [self-contained package workflow](../mac-film-package/) to include the original Windows opaque ray stage, its reflection map and the native Metal support objects. A development player can be built with `BOO_BUILD_ORIGINAL_RAYS=1` and a **new** `FILM_PLAYER_APP` destination. For a development build, separately select the verified raster and ray directories with `BOO_ORIGINAL_OPAQUE_DIR` and `BOO_ORIGINAL_RAY_DIR`. Neither option activates the shader by itself.

The runtime also requires explicit `BOO_ALLOW_PARTIAL_RAY_SCENE=1`, `BOO_ORIGINAL_LIVE_SCENE=1`, and an enabled director. A source opaque draw, exact film sample, current timeline and compatible camera are prerequisites. Missing, pending, stale or unsupported inputs leave the graph's raster image intact. Source practical lights require raster fallback until the ray shader can bind their resources. The separate mesh shadow option has its own status. Original diffuse path shading is separately selectable as described below. Denoising is unavailable.

The Technologies window reports the latest submitted frame. For a ray draw, its completion callback must succeed before the window can say that the command finished on the GPU. A previous completion on the same timeline is labeled with its sample. A seek discards old callbacks and history. Raster fallback is reported even if an older ray command completed. This does not measure ray hits, establish onscreen presentation or imply every playback frame was ray shaded.

The render thread never waits for the ray atlas. The ordinary player has no known future live camera or audio snapshot to prefetch. An advancing sample can therefore miss on every frame. The package verification deliberately holds one exact 105-second input and waits offscreen. It compares the final RGB pixels against the same live source sample rendered with rays disabled and checks fallback during seek and when live inputs are absent. At 250 seconds another check enables practical lights and requires the ray fallback to preserve every pixel of the lit raster control. The [overlay tests](../mac-film-ray-overlay/) additionally cover other timestamps, per-shader ray counters and unchanged depth and distances. Consult them for the omitted geometry and other limits.

The small status test can run without a Metal device.

```sh
scratch=$(mktemp -d)
swiftc platform/mac-film-ray-player/RayPlayerStatus.swift platform/mac-film-ray-player/tests/main.swift -o "$scratch/status"
"$scratch/status"
rm "$scratch/status"; rmdir "$scratch"
```

[Compact M6 results](evidence/m6.txt) include the two offscreen comparisons, signature and digest checks, expected rejections and status tests. These are local checks of an ad-hoc signed bundle. They establish neither current-window presentation nor continuous playback performance.


## Original diffuse path controls

In a ray-capable build with partial coverage explicitly enabled, choose **Playback → Original Diffuse Path**. Off uses ordinary source ray shading when eligible. Low, Medium and High request one, two and four diffuse paths per eligible receiver. The equivalent startup values are `BOO_ORIGINAL_PATH_LEVEL=0`, `1`, `2` and `3`. The default is Off. These controls still require the ray shader, shared live camera, director, timing and explicit partial-scene opt-in. An invalid startup level keeps ordinary shading and reports a configuration error. The same optional shader payload supplies every level.

Changing the mode invalidates the previous scene request. Each prefetch and draw uses the exact selected level in its Scene bytes. The player uses a fixed spatial seed, without temporal accumulation, denoising or simulated look-ahead. If the exact scene is not available on time, it keeps the existing raster frame. Source practical lights take priority over path shading until the ray pass can bind those resources.

**Command-T** reports the selected frame's outcome. A completed Low or Medium command proves that the source shader ran with that budget. Neither level emits the source's four-path marker. High can confirm path execution only when that command's private, zeroed GPU buffer contains the source marker after successful completion. The source writes the marker on a sparse 16-pixel grid. A clear marker leaves per-pixel execution unverified. Subsequent fallback and mode changes cannot promote old evidence. The status does not certify display presentation or complete geometry.

The [cross-GPU path fixture](../mac-film-original-path/) measures the original lighting on identical inputs. The [signed package verification](evidence/m6-path.txt) compares final RGB at 105 seconds against the ordinary source ray draw, checks exact practically-lit raster fallback at 250 seconds and exercises mode changes, missing resources and seek handling.

## Spatial resolve status

With the [optional resolve payload](../mac-film-package/README.md#optional-original-spatial-resolve), Command-T reports the source spatial resolve separately from the original ray and path stages. Its submission records whether the spatial pass actually encoded. Completion applies only to that Metal command and timeline. A later fallback can report that an earlier sample completed, while a seek or mode change clears the previous evidence. A completed High path marker alone cannot confirm denoising. Neither completion proves display presentation or 60 fps. The player never requests held-image accumulation.

The signed, relocated package test at 105 seconds recorded **18,179 of 57,600 final RGB pixels** changed by spatial filtering relative to fully lit High rays. Missing and tampered resolve inputs preserved every control pixel. The independent audit rechecked the package signature, all 23 asset digests, and its three resolve files totaling 37,657 bytes; no GPU timing or visible playback was measured. [Packaged results](evidence/m6-packaged-resolve.json).
