# Original ray shading in the experimental graph

The opt-in pass runs the converted Windows `VSMain` and `PSMain -DM2_RT` on eligible authored opaque geometry. The graph renders its existing fallback first. When the exact source snapshot is ready, the pass loads HDR and stored D32, shades at **equal hardware depth**, writes HDR only, and leaves depth, scene distance and focus distance unchanged. Glass subsequently reads the updated scene color. The default build and the running player are untouched.

## Scope and identity

The [ray coordinator](../mac-film-ray-coordinator/) prepares the atlas on its serial worker. Its TLAS includes the shared authored meshes, selected visible and ray-only city modules, the [original aircraft and lifts](../mac-film-ray-vehicles/), and the [parcel case, winch line and dock](../mac-film-ray-parcel/). The explicit scope uses canonical full-film input, English blimp signs and source corridor jets. It still omits independent birds, some watercraft, drifting petals, dynamic physics and deforming cloth. This partial scene can miss shadows or reflections from omitted geometry. The canopy fabric (kit 4, material 21) is excluded from primary drawing. Its ray geometry uses the undeformed BMESH rest shape, so secondary rays that include mask 2 can intersect the wrong cloth pose. Full-scene requests stay on the fallback. Interactive cameras, unsupported lighting modes, jitter, accumulation, split denoiser guides, and unvalidated timing also stay on fallback.

The atlas builds the raster batch list on its worker. Each draw starts at the actual snapshot instance index, including gaps for skipped glass and cutouts. The vertex and fragment stages bind the same instance records, geometry offsets, indices and vertices. The hardware hit's user instance ID addresses that exact table. Generated packets can be hit by rays but are not primary-shaded by this overlay. Visible opaque city packets can additionally be shaded with the guarded [source city ray option](../mac-film-ray-city/). The surrounding graph continues to own sky, glass, foliage cutouts and the city raster pass. Ray-mask-2 materials, including material 21, are deliberately excluded as primary surfaces.

The pass borrows the original opaque renderer's material textures, samplers and immutable scene catalog. It binds the graph tensor texture when supplied. The scene key includes the full shader constants and the source renderer's effective non-Lite wetness flag. Source advanced practical lights and denoising remain disabled in this configuration. If the source raster graph requests validated practical city lights, ray prefetch declines conservatively. When those lights are active, ray replacement is skipped and reports that ray shading lacks the matching lights; the practically lit raster HDR is retained. The graph accepts the ray pass only with a valid, nonseeking live sample and source camera, matching sample and timeline IDs, a successful source opaque draw, and a snapshot of the same scene. Missing resources, a build in progress, exhausted command-buffer capacity, or a mismatched or invalidated input returns without creating a ray encoder.

## Build and test

The translated Metal `Draw` argument needs 32 bytes because its first
member is a 16-byte-aligned `float4`. The raster, rays, city and façade
passes now share a host layout that keeps the instance index at byte 16
and supplies the trailing padding. On the M6, Metal API validation
rejected the former 20-byte binding in both `VSMain` and `PSMain`.
The [headless scheduling test](../mac-film-ray-scheduling/) then passed
with `MTL_DEBUG_LAYER=1` at 360p and 1440p, including the original control
and the specialized receiver and lighting passes.

The graph build flag is `BOO_BUILD_ORIGINAL_RAYS=1`. The running graph additionally requires `BOO_ORIGINAL_OPAQUE_DIR`, `BOO_ORIGINAL_RAY_DIR` and explicit `BOO_ALLOW_PARTIAL_RAY_SCENE=1`. The shader directories must contain the previously verified [raster and material shader batch](../mac-film-shader-batch/) and [ray libraries and reflection](../mac-film-ray-query/). Missing either the build flag or runtime opt-in leaves the original pass unavailable. This increment includes the experimental graph build, not a packaged player or an ordinary-playback default.

Run the offscreen source framebuffer check:

```sh
bash platform/mac-film-ray-overlay/verify.sh /path/to/raster-work/build /path/to/ray-work/out
```

Run the complete Swift graph and presentation check:

```sh
BOO_BUILD_ORIGINAL_RAYS=1 BOO_TEST_ORIGINAL_RAYS=1 \
BOO_ORIGINAL_OPAQUE_DIR=/path/to/raster-work/build \
BOO_ORIGINAL_RAY_DIR=/path/to/ray-work/out \
BOO_ALLOW_PARTIAL_RAY_SCENE=1 bash platform/mac-film-integration/verify.sh
```

The [source framebuffer check](evidence/m6.txt) uses the actual graph source renderer and material resources, 320×180 HDR, D32, linear distance and focus. It copies the fallback attachments inside the same command before attempting ray shading. This avoids attributing differences across two separate raster renders to the overlay. It checks nonzero counters written by the original ray fragment shader, covered HDR changes, and byte-identical depth and distance/focus before and after. Missing coverage, invalidated timing and a stale camera must preserve every attachment. The [complete graph check](evidence/graph-m6.txt) also exercises the final displayed BGRA pixels, a backwards seek, and a real subsequent sample supplied through the exact look-ahead API before its first presentation.

These checks establish that the ray shader executes with coherent identities and that its color reaches the graph. They do not establish full-film visual parity, full-scene ray visibility, denoiser equivalence, or real-time availability during continuous playback. The automatic graph path requests the current sample; a stable or repeated sample can receive the asynchronous result. A caller with the actual future live input and validated camera can call `prefetchOriginalRay` before the first presentation of that sample. Without sufficient exact look-ahead, an advancing frame can miss its deadline and remain on fallback. The coordinator can retain at most three command-buffer acquisitions here. Atlas memory, build and cache costs remain as documented in the atlas and coordinator modules. A device/command failure after encoding still invalidates that Metal command as a whole.


The separately selected [original diffuse path option](../mac-film-original-path/) runs inside the same material shader. Path level defaults to Off. The native request applies and validates identical options for prefetch and draw, invalidates prior modes and preserves the fallback if an exact scene is missing. High receives a command-local counter buffer so completed path evidence cannot be attributed to another frame.
