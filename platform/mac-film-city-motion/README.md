# Original vessel, buoy, wake and traffic packets

This source-derived provider restores the original Phase 3 Shanghai cruise
vessel and wake, and the Shenzhen patrol craft, four channel buoys, wake and
road-traffic capsules. It calls the existing shared Windows mesh builders,
poses and cue predicates; it preserves material IDs, transforms, actor order,
Lite traffic spacing, reduced-flash motion and the Shanghai vessel frustum
check. The wake and traffic are marked raster-only, as in the source. The
provider rejects invalid, degenerate or unsupported frame/camera inputs and
returns no packets on failure.

The opt-in original source graph requests this category with
`BOO_ORIGINAL_CITY_MOTION=1` and `BOO_ORIGINAL_OPAQUE_DIR=<shader-build>`.
The default remains off while full playback, presentation and frame cost are
unverified. The bridge retains the same source Scene, camera, material maps,
SIREN field, and optional practical lights as the original opaque draw. All
geometry, instance and binding validation completes before issuing any packet;
a preparation failure keeps the preceding frame intact. The Technologies panel
reports the pass separately and distinguishes configured, encoded, inactive
and fallback states without claiming a separate GPU completion.

At 250s the source selected 90 submesh packets: 23 solid vessel/buoy packets
and 67 raster-only wake/traffic packets. At 86s the original Shanghai camera
culls the vessel. The current original-ray atlas does not contain the solid
vessels and buoys. When any are active the graph retains the raster result and
reports ray fallback; when the category is inactive or preparation fails,
original rays remain available. This is a temporary coverage limitation, not a
quality or performance optimization. Restoring ray/path coverage requires
adding these original solid meshes and poses to the exact ray scene, then
revalidating the combined frame.

```sh
bash platform/mac-film-city-motion/verify.sh
bash platform/mac-film-city-motion/verify-gpu.sh
BOO_TEST_CITY_MOTION_DIR=<validated-shader-build> bash platform/mac-film-integration/verify.sh
```

The source verifier extracts the original Phase 3 draw block from the current
Windows source and compares packet order, categories and all transform bytes
across 336 cue, camera, quality, motion and reduced-flash cases. It covers a
visible Shanghai vessel, Shenzhen craft/buoys and traffic, backward seek, and
invalid/uninitialized camera rejection. The Metal preparation check validates
immutable geometry buffers, exact source instance ABI, seek and atomic failure;
it does not itself run a shader. The GPU-completed graph check exercises the
source shader, source glass/façades, disabled and injected-preparation fallback,
seek/repeat, and a missing shader. The ray-enabled graph check confirms both
active-solid fallback and continued ray rendering when the category is
inactive or fails to prepare. [Seven-shot evidence](evidence/README.md) records
the small measured 250s difference and reference limitations. No performance,
complete ray coverage or full-film parity claim follows from these checks.
