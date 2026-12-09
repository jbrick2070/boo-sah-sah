# Isolated diffuse IBL term evaluation

This experiment computes diffuse-irradiance and response terms needed by
`platform/mac-film-path-split`. It is **not connected to the film player**. It
ports the diffuse-roughness (`0.94`) paths from `sampleIblEnv` and the material
combination in `assets/shaders/m2_mesh.hlsl`: outdoor sky ambient plus the
original night environment; dawn environment blending; the bathroom window
hemisphere, optional traced-GI blend or warm bounce; source `f0`, diffuse
occlusion, metallic response, and material-20 irradiance-dependent sheen.
It samples the original RGBA16F HDR environment array with wrapped horizontal
and clamped vertical trilinear sampling at the source mip of 7.52.

The standalone test feeds evaluated source sky, street-furniture and sky-subject
material overrides, and initial surface terms into the diffuse calculation.
It supplies sampled base, normal and ORMT values,
geometry, stage trim, indoor classification, contact AO and optional bathroom
GI. The current film mesh shader does not yet provide all original values.
Original texture filtering, procedural material finishes and later wetness and
normal edits, indoor classification, contact AO and actual traced bathroom GI
remain incomplete. Glass, direct or specular lighting, emissive, post-lighting
effects, and full-scene path irradiance are also outside this experiment. The
diffuse output must enter source shading at its original location; adding it to
the present simplified film HDR would double count ambient. The environment
fixture is real; scene conditions are controlled inputs and not an image-quality
comparison with a Windows film frame.

`bash platform/mac-film-ibl-material/verify.sh` compares coupled Metal sky,
initial surface and diffuse results to an independent scalar CPU implementation,
including original HDR samples, outdoor, dawn and bathroom branches, traced
bathroom GI, palette switching, material-20 sheen, mirror f0, AO and metalness.
The CPU interpolates raw half-float environment texture bytes. The test uses
selected source-table intervals and controlled part/material fixtures; it does not compare
Direct3D sampler output or the actual film renderer. One M6 run passed 4,096
coupled fixtures with maximum RGB error 0.00205255 and RMS 0.00002415 across
irradiance, material response, diffuse and f0. The coupled fixture uses four
sun overrides, the first 256 street-furniture seeds and controlled sampled
normals, including sky-subject normal resets; broader sky and normal cases are
checked separately below.

`FilmSky.metal` ports the source ambient sky tables, sun direction, opening-dusk
timing, sun override, sky-knot selection and grade, and city-night ramp. These
feed the IBL calculation in the standalone test; neither is connected to a
scene. The caller must supply actual film time, daylight, act, show flags and
override state/direction. `bash platform/mac-film-ibl-material/verify_sky.sh`
compares Metal output against independent scalar calculations whose tables are
parsed from the original HLSL. One M6 run passed 7,200 cases including 2,400
sun overrides and 433 dusk cases, with maximum vector error 0.00000012. Some
cases fall on opposite sides of a table knot due to transcendental rounding;
their interpolated values agree. This checks diffuse ambient inputs, not the
procedural sky visible to the camera or film-image parity.

`FilmMaterialInputs.metal` evaluates the original initial tangent-space normal,
including face orientation, degenerate tangent fallback, distance fade,
aircraft/district/mirror fade and city-sky normal reset, plus initial source
roughness/metalness clamping. It expects sampled values after any relevant
`streetFurniture` and `citySkyFinish` adjustments; subsequent normal changes
and material finishes remain the caller's responsibility. Run `bash
platform/mac-film-ibl-material/verify_material.sh` to compare with independent
CPU calculations. An M6 run passed 8,192 controlled cases with maximum error
0.00000012. This checks the calculation, not full material parity or actual
film texture filtering. All build products are temporary.
