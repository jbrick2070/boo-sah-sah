# Optional original ray shader in the player

Use the [self-contained package workflow](../mac-film-package/) to include the original Windows opaque ray stage, its reflection map and the native Metal support objects. A development player can be built with `BOO_BUILD_ORIGINAL_RAYS=1` and a **new** `FILM_PLAYER_APP` destination. For a development build, separately select the verified raster and ray directories with `BOO_ORIGINAL_OPAQUE_DIR` and `BOO_ORIGINAL_RAY_DIR`. Neither option activates the shader by itself.

The runtime also requires explicit `BOO_ALLOW_PARTIAL_RAY_SCENE=1`, `BOO_ORIGINAL_LIVE_SCENE=1`, and an enabled director. A source opaque draw, exact film sample, current timeline and compatible camera are prerequisites. Missing, pending, stale or unsupported inputs leave the graph's raster image intact. Source practical lights require raster fallback until the ray shader can bind their resources. The separate mesh shadow option has its own status. This work does not enable path tracing or denoising.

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
