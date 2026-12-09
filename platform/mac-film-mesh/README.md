# Incremental film mesh renderer

`FilmMeshRenderer` is a reusable Metal render-encoder component for the original
Glass Orchid, enamel cathedral, microbial sanctuary, dawn alcove, Taipei 101,
surveyed basin, Shenzhen eVTOL and Shanghai trestle
BMESH assets and the original BC7 sRGB albedo,
BC5 tangent-space normal, and BC7 linear ORMT arrays. It uses the original
full-film camera, the authored orchid kit placement including the late keepsake
scale/position, source-derived main-orchid stem, blade and opening-reveal poses,
and two additional terrace planter orchids with source-derived
per-part wind and courier wake, and selected cathedral part visibility and
translation rules. The planter pose assumes the default Family edition at full
motion; each glass submesh follows the same pose in the deferred pass.
The Taipei and sanctuary kits are omitted during the Shenzhen act, when the
Shenzhen kit and six-rotor aircraft are drawn using the authored aircraft pose,
nacelle tilt and rotor rotation. Taipei follows the authored kit
placement and dawn-finale transform and omits the corresponding parts during
the final bathroom shot. For the known Taipei kit CRC, two legacy ground
submeshes are replaced by the surveyed basin, as in the Windows renderer. It accepts an
existing render encoder, so a later film renderer can compose it with other
geometry. The host must supply a `.depth32Float` depth attachment and a Metal
library containing `FilmMesh.metal`.

An optional scene-occlusion mode also reads an existing linear ray-distance
texture and writes surviving mesh distances to a second color attachment. The
isolated `platform/mac-film-integration` graph exercises that mode before bloom
and compositing; see its README for the important limitations.

Run `bash platform/mac-film-mesh/verify.sh /tmp/boo-film-mesh.png`. This loads
the original assets through their CRC-validating loaders, compares texture-on
and texture-off Metal renders, checks camera movement and deterministic repeat,
and confirms that the orchid is omitted in the Shenzhen act. The test checks
planter cue boundaries, planted roots, per-part motion, and the 196-second
planter image against the main orchid alone. It compares GPU
normal reconstruction and isotropic GGX with independent CPU reference values,
and compares two sampled texels per slice and mip of the BC5 normal array with
an independent CPU BC5 decoder. It also checks that independently disabling
normal and ORMT maps changes the rendered image. It renders the cathedral on its
own and with the orchid, and checks selected part-activation boundaries and
translations against explicit values from the Windows film logic. It separately
renders the Taipei kit at 10 seconds and checks its part activation, transform
and basin replacement. It also checks Shenzhen act boundaries, the aircraft
origin and rotor pivots, and compares a 250-second capture with the aircraft
enabled and disabled. The Shanghai insert selects the original river camera and
trestle from 82 to 90 seconds, as well as the upstream-generated police
helicopter and its authored motion and rotor transforms. The verifier checks
the insert boundaries, camera and rotor hubs and compares captures with the
helicopter enabled and disabled. The saved image shows Shanghai at 86 seconds. Its temporary
build is deleted on exit. The microbial and dawn meshes are checked separately
at 175 and 350 seconds, including the authored reveal timing and rise, baked
iris data and vane pivot. The requested image shows dawn; a second image with
`.microbial.png` appended shows the microbial sanctuary. It requires BC
texture compression support.

These are original mesh kits with the original isotropic direct-GGX body and a
diagnostic light. It does not yet implement the full original material model,
the full IBL, clearcoat, multi-scattering, general transparency, the Taipei damper's animation, other cathedral animation and physics,
or RT. The Taipei mesh still contains its original static city blocks; Windows
replaces some with generated city modules, which are not yet ported. Shenzhen
also retains its original blocks and lacks generated city modules, aircraft wake,
refueling pair, motion blur and other animated scene components. The Shanghai
insert lacks generated river vessels, birds, city effects, and the complete
original lighting and transparency. The microbial iris uses the original baked
vane track and the same live iris angle as the source graph when the camera
snapshot is valid. The angle returns to neutral when the renderer clears or
rejects that snapshot. The renderer reports
whether all four tracks loaded and uses the original scripted fallback when a
track is missing. Director-driven modulation, loose-petal animation and full materials
are not yet ported. The screen-space orbital cutaway is handled by the separate
`mac-film-orbital` shader. Normal-map
samples are checked against a CPU decoder; BC7
sample/color parity and full image quality against Windows remain unverified.
It is not a completed film renderer or evidence of image parity. Its GPU timing
is only for this diagnostic draw.

The main orchid now uses the original root-anchored stem sway and per-part
blade rotations, with the source camera's opening-reveal scale and late-vase
placement in both opaque and deferred-glass passes. It assumes the default
Family, full-motion settings; Midnight, reduced motion and user-adjustable
motion are not yet routed. `verify.sh` extracts the original Windows
`poseOrchid` source into a temporary reference and compares 17,280 matrix
components across 15 times, 24 part IDs and four reveal cases. A separate
ray-scene verifier compares posed hero/planter/cathedral intersections with
actual raster depth at 105 and 196 seconds. The optional `BOO_CAPTURE_HERO=1`
adds six isolated hero images to the test output. The full-graph before/after
comparisons and their limitations are in `evidence/hero-motion/README.md`.

The fallback now applies the authored coverage for material slices 29 and 36
before those fragments write color or depth. The mesh verifier also runs
`bash platform/mac-film-mesh/verify-cutout.sh` to exercise the threshold
across its three fallback fragment programs. The
[1440p comparison](../mac-film-depth-attribution/evidence/2026-12-09-authored-cutouts/README.md)
shows the restored foliage coverage around 2:34.
