# Isolated diffuse IBL term evaluation

This experiment computes the diffuse-irradiance and response terms needed by
`platform/mac-film-path-split`. It is **not connected to the film player**. It
ports the diffuse-roughness (`0.94`) paths from `sampleIblEnv` and the material
combination in `assets/shaders/m2_mesh.hlsl`: outdoor sky ambient plus the
original night environment; dawn environment blending; the bathroom window
hemisphere, optional traced-GI blend or warm bounce; the source `f0`, diffuse
occlusion, metallic response, and material-20 irradiance-dependent sheen.
It samples the original RGBA16F HDR environment array with wrapped horizontal
and clamped vertical trilinear sampling at the source mip of 7.52.

Inputs deliberately include the **already evaluated** base color, metalness,
AO, normal, stage trim, source sky-knot values and grade, night amount, time
ramps, and optional bathroom GI. The current film mesh shader does not yet
produce the original values. In particular the original normal and material
textures' full filtering, procedural material finishes and wetness, indoor
classification, contact AO and the actual traced bathroom GI are not ported
here. Nor does this include glass, direct or
specular lighting, emissive, the source post-lighting effects, or full-scene
path irradiance. The diffuse-IBL output must enter the source shading at its
original location; adding it onto the present simplified film HDR would double
count the existing ambient. The environment fixture is real; input scene
conditions are controlled test values and are not an image-quality comparison
with a Windows film frame.

Run `bash platform/mac-film-ibl-material/verify.sh`. The standalone test uses
the original HDR texture and compares thousands of Metal evaluations to an
independent scalar CPU implementation, including sky direction, indoor and
outdoor branches, traced bathroom GI, palette switching, material-20 sheen,
mirror f0, AO and metalness. CPU sampling independently interpolates the raw
half-float environment texture. Temporary build products are removed on exit.
An M6 run passed 4,096 fixtures with maximum absolute error 0.001955 and RMS
error 0.000096 across RGB irradiance, material response, diffuse and f0.
This check does not compare Direct3D sampler output or the actual film renderer.

`FilmSky.metal` separately ports the source's ambient sky tables, sun direction,
opening-dusk timing, interactive sun override, sky-knot selection and grading,
and city-night ramp. Its outputs are suitable inputs to the outdoor IBL
calculation above, but the two experiments are not yet connected to each other
or to a scene. The caller must supply the actual film time, daylight, act,
show flags and override state/direction.

Run `bash platform/mac-film-ibl-material/verify_sky.sh` to compare Metal output
against independent scalar calculations whose table data is parsed directly
from the original HLSL. One M6 run passed 7,200 cases (2,400 with a sun
override and 433 opening-dusk cases), with maximum vector error 0.00000012.
Two cases fell on opposite sides of a table knot due to transcendental rounding;
their interpolated values agreed. This checks the diffuse ambient inputs, not
the procedural sky visible to the camera or source-film image parity.
