# Exact ray scenes for moving playback

The existing source shader path can prepare a frame asynchronously when its director and camera inputs are known. During ordinary playback those inputs first arrive on the current frame. A later camera may change ray-only city selection, and a new iris or vehicle pose can move an occluder even within one shot.

Set `BOO_ORIGINAL_RAY_PIPELINE=1` to allow a warm frame to build a fresh top-level acceleration structure (TLAS) in the command buffer that shades that frame. This also requires the optional original-ray build, verified shaders, live source inputs and explicit partial-scene opt-in documented in [the ray overlay](../mac-film-ray-overlay/README.md). It is off by default. Ordinary asynchronous prefetch of supplied exact future inputs remains available in both modes.

## What can be reused

The cold worker can publish a read-only view of the asset buffers and completed bottom-level acceleration structures (BLAS). The view contains no frame TLAS, instance data, draw list or camera. The worker owns any missing BLAS builds. Both scheduling paths run the same source packet evaluation and packer. The current route consumes the actual frame and camera, rebuilds transforms, masks, ordered metadata and draw lists for that frame, and encodes the fresh TLAS before the original rays. This includes rigidly moving or articulated objects that use immutable local triangles. It cannot certify a simulation that changes local vertices. A demand for deformed triangles explicitly fails coverage preflight.

A current request must be primed. Acquisition compares the full demand key including generation, timeline, scene revision, edition generation, sample, camera/lens, viewport and 160 scene bytes alongside source controls. A seek or failed timing invalidates the old generation. If the worker has separately published that exact key, the existing published scene is still eligible. Otherwise the warm current route requires completed BLAS for every selected packet. Unknown geometry queues cold preparation and preserves raster for this frame. Unsupported coverage, practical-light resources or an incompatible packet family retain their existing fallback.

## Threading and memory

The foreground path uses try-locks for the mailbox and shared evaluator. It does not wait for the worker, submit a command, wait for Metal completion, or build a missing BLAS. The application still performs real CPU scene evaluation, packet packing and Metal allocations in its render callback. Their wall-clock costs, OS allocation behavior and sustained presentation rate need separate measurements on the target presentation setup.

The default pass limits retained submissions to three. Each same-command build caps instance descriptors, shader instance data, TLAS allocation and scratch at 32 MiB. This bounds requested transient storage in these four resources to 96 MiB for that pass. The immutable geometry atlas, completed worker snapshots, CPU vectors, render attachments and Metal allocator overhead are additional. A retained command and a completion lease keep the TLAS, BLAS, shader buffers, descriptors and scratch alive until consumption completes. No older frame geometry or lower-quality shading is substituted if a budget or resource check fails.

## Offscreen verification

With the verified ray and raster batch directories available, run:

```sh
platform/mac-film-ray-current/verify.sh "$ray"
BOO_ORIGINAL_RAY_RESOLVE_DIR="$history" \
  platform/mac-film-ray-current/verify-graph.sh "$ray" "$raster"
```

The first fixture compares five distinct moving/animated inputs against independently built exact scenes. It holds the cold worker, places an unsignaled Metal event before the new TLAS build, and compares GPU traversal and converted ambient-shader results. It checks mismatched camera, lighting, edition and timeline, explicit deformed geometry, busy evaluator, missing immutable triangles, allocation limits and retention through seek and completion. The graph fixture compares first-presentation offscreen images from the moving inputs at 105 s and 250 s against independently settled asynchronous images. These tests do not launch the player or establish a sustained frame rate.

The graph verification enables source SIREN caustics, city and city rays, rigid city motion, façades, extended glass and high path mode. Particles remain enabled. Providing the verified history directory also asserts that spatial resolve was encoded. Output consists of offscreen 320×180 BGRA pixels. The beginning of each series may wait for a cold atlas before testing five consecutive frames at 800-sample intervals. Only the control graph may retry those five frames; first-attempt availability in that control is scheduling-sensitive. See [M6 results](m6.txt).
