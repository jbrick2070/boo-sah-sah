# Original parcel and winch ray geometry

This isolated provider prepares the original Taipei parcel case, its winch
line, and the fixed dock for the partial Metal ray atlas. It reuses the source
`buildParcelHardware` meshes, materials, selection rules, and exact extracted
Windows pose branches, including the baked PhysX `parcel_case` track. Motion and
reduced-flash settings follow the source. The line uses the source's scaled,
rotated affine transform; seeking is a pure function of the selected film frame.
The 163–173.5-second track is applied when covered; outside it the original
procedural pose is used. Missing or nonfinite bake data fails provider creation
rather than silently substituting a different trajectory.

`makeParcel(assetRoot, error)` creates the standalone provider. `appendParcel`
combines it with an existing generated-geometry provider, retaining the earlier
provider's mesh and packet order and appending parcel mesh IDs. Both forms
reject mismatched source evaluations; the composite also propagates missing
camera and child errors without returning partial packet lists. Provider meshes
are immutable. The composite copies mesh data on creation; GPU buffers and
acceleration structures have the existing atlas costs.

This module is not wired into the player. The current native renderer does not
yet draw these generated parcel objects as matching visible raster geometry;
enabling their secondary ray intersections alone could create invisible
shadow-casters. Integrate the matching source raster objects, camera, frame,
quality and failure lifecycle before enabling the combined provider in a live
scene. Birds, loose petals, dynamic physics actors and deforming cloth remain
outside this isolated increment. No frame-time or full-scene claim is made.

Run the source, hardware and original ambient shader checks with the converted
original ray shader directory:

```sh
bash platform/mac-film-ray-parcel/verify.sh /path/to/ray-work/out
```

The test compares selection and every matrix with an independently compiled
complete Windows transform, exercises cue boundaries and motion controls,
checks Metal TLAS hit/miss/mask output against the CPU geometry oracle, and
checks composite IDs and original ambient queries. See [M6 results](evidence.txt).
