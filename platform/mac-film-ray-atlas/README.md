# Native Metal ray scenes from film packets

This Objective-C++ module prepares the acceleration structures and geometry buffers needed by the original ray-enabled film shaders. It consumes the shared [scene catalog and evaluator](../mac-scene-evaluator/) and draws nothing. It has no dependency on the player, render graph, Windows host, or a running application.

## Calling the bridge

1. Create an `Atlas` with the Metal device and a shared, immutable `Catalog`. Creation reserves one geometry buffer pair and an offset table. Each catalog mesh or generated module uploads its 64-byte BMESH vertices once. Rebasing preserves source triangle order and all vertex attributes. Each submesh receives a stable atlas-local geometry ID.
2. On a single preparation worker, call `prepare(frame, camera, aspect, error)`. This evaluates both visible and ray-only city placements using the supplied camera. Alternatively, call `prepare(evaluation, error)` if the caller already owns an evaluation for that sample. The latter consumes exactly the supplied packets. The evaluator does not record whether ray-only selection was enabled, so callers using it for film rendering must request `traceCity=true`.
3. On success, hold the immutable `Snapshot` through command completion. Bind its `scene`, `vertices`, `indices`, `meshFirstIndices` and `sceneInstances` to the reflected ray shader symbols of the same names. Call `declareResidency` on the compute or fragment render encoder to declare the indirectly referenced BLAS. Bind the original material textures, sampler, scene constants, other shader resources and render targets separately. On error, use the existing fallback for that sample. No previous TLAS is returned.

The atlas lazily builds one indexed BLAS per selected submesh. Repeated placements and later samples share the same BLAS. Every successful call creates an independent TLAS and instance buffer. Authored instances precede visible and ray-only city instances in the evaluator's order. Per-instance transforms, inverse, material slice, building seed and part/LOD flags use the extracted Windows 112-byte layout. Separate CPU metadata maps each result back to its source mesh/submesh and actor or placement.

The Windows routing assigns mask 2 to materials 3, 4, 18, 21, 35 and 40. All other materials receive mask 1. Only 29 and 36 generate nonopaque triangle candidates, allowing the original shadow shader to sample the alpha texture. Triangle culling is disabled for both masks. The verification script checks these rules against the current DXR source.

**Resource ownership matters for the original fragment shader.** The TLAS user ID indexes this snapshot's instance buffer. Its geometry ID indexes this atlas's offsets. The current authored raster renderer uses independently packed IDs. An integration must map raster IDs to these instances or arrange stage bindings to match each shader's use. In particular, any original fragment routine that uses both a raster instance ID and ray-hit IDs must see one consistent instance/geometry table. Binding the TLAS alone can produce plausible but incorrect material or UV lookups.

## Verified on Apple M6

Run the standalone hardware, source and lifetime checks from the repository root.

```sh
bash platform/mac-film-ray-atlas/verify.sh
```

To also run the original converted ambient and alpha-shadow kernels, supply the [compiled ray libraries](../mac-film-ray-query/) and the [retained raster fixture](../mac-film-shader-batch/) containing both exported foliage packets.

```sh
bash platform/mac-film-ray-atlas/verify.sh /path/to/ray-work/out /path/to/raster-work/build
```

[Compact hardware results](evidence/m6.txt) cover 48, 86, 105, 175, 250, 275 and 350 seconds. For every packet, the verifier compares world transform, material, seed and flags to the source evaluation. For every selected triangle in every distinct submesh, it follows the atlas's rebased indices and checks the entire referenced vertex against the BMESH. Sparse GPU probes in each scene return instance ID, primitive ID, material, seed, part, distance and UV. An independent double-precision CPU intersection with the reported source triangle verifies the world hit and barycentric UV. Isolated probes additionally check the nearest triangle by exhaustive CPU traversal, including an offscreen-only city placement and the baked iris at two director angles. Tests also cover wrong masks, a backward seek, a retained TLAS after its atlas has been released, singular/nonfinite transforms, corrupt packet metadata, and the orbital cue's explicit empty result.

The optional alpha check evaluates the original shader on 2,304 camera rays per foliage material. Each M6 output is compared to a fresh run of the earlier independently packed fixture. The ambient geometry is also checked against the CPU oracle. Prior [M6/RTX evidence](../mac-film-ray-query/evidence/comparison.json) independently records the per-ray cross-device agreement for that fixture. This bridge test does not run a new RTX capture of the full packet scenes.

## Coverage and cost

The atlas covers rigid transforms of the evaluator's authored meshes, baked moving parts such as the iris and damper, and selected generated city placements. Evaluation is explicitly partial. A [generated rigid vehicle provider](../mac-film-ray-vehicles/) adds aircraft and lifts on explicit request. Instantiate the atlas with the immutable provider and pass the full frame and camera to evaluate both sources. Generated origins are appended after authored and city origins and retain their own mesh/submesh namespace. Independent birds, surface traffic, physics actors, drifting petals and deforming meshes still require additional source data. The orbital insert has no active packet scene. Raster-only decorations such as the media façades and horizon sectors do not belong in the source TLAS. Missing or invalid supplied geometry, transforms or GPU builds cause preparation to fail closed.

Building this atlas reserves roughly 145 MiB for GPU-accessible source geometry in addition to the CPU catalog. The evidence lists each frame's active and accumulated cached BLAS sizes, plus its TLAS size. There is no cache eviction, BLAS compaction, TLAS refit, asynchronous publication, or frame-time guarantee. Scratch allocations are released after each completed build batch; each batch contains at most 12 BLAS and stops adding work after its scratch requirement reaches 16 MiB. A single large geometry may exceed that threshold. Use a preparation worker and budget allocations before considering opt-in player integration. This proof neither changes the live fallback nor measures presentation or denoiser performance.
