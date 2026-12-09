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

The Mac film graph uses the same extracted pose for its visible parcel,
winch line and dock and for their intersections in the partial ray atlas.
Both read the source motion and reduced-flash controls from the validated
live frame. The mesh renderer uses the corresponding original kit meshes.
The graph skips both draws and intersections in river and orbital inserts
and at the same kit and act boundaries. The ray provider adds these objects
as secondary-ray geometry. The visible raster pass still owns their
primary surfaces. Asset lookup uses the open film's asset root, and
missing or invalid baked data prevents initializing the partial ray
overlay while the fallback renderer remains available.

Birds, loose petals, dynamic physics actors and deforming cloth still
need integration. This test covers geometry and rendering identity.
Frame time and presented playback require their own checks.

Run the source, hardware and original ambient shader checks with the converted
original ray shader directory:

```sh
bash platform/mac-film-ray-parcel/verify.sh /path/to/ray-work/out
```

The test compares selection and every matrix with an independently compiled
complete Windows transform, exercises cue boundaries and motion controls,
checks Metal TLAS hit/miss/mask output against the CPU geometry oracle, and
checks composite IDs and original ambient queries. See [M6 results](evidence.txt).
