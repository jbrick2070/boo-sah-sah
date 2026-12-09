# Isolated film material finishes

This standalone Metal experiment ports **selected** ordered portions of
`assets/shaders/m2_mesh.hlsl` before the diffuse-lighting calculation:

- Cathedral stela brass (material 12, parts 200–207), including etched UV detail.
- Cathedral enamel (material 20, parts 210–215), including the
  irradiance-dependent sheen value needed by the diffuse-IBL replacement.
- Bathroom nickel and botanical base/roughness adjustments.
- The original procedural puddle mask and both the legacy and wetness-v2
  material-1 pavement base/roughness adjustments, including the protected and
  dusk gate.

Inputs are already sampled and include any earlier `streetFurniture` and
`citySkyFinish` changes, source UV derivatives, surface vectors and the actual
scene flags. The caller must also calculate the original protected-surface and
inside-bathroom predicates. This component is not connected to the graph or
player, and its outputs are not a finished source material. It omits, among
others, the actual texture filtering, remaining city/aircraft/furniture
finishes, local ground wick and spray, facade treatment, wet normals and rain
rings, derivative-based specular antialiasing, glass, lighting and post effects.
The path shader still needs matching full material and geometry behavior; do
not apply this pass to arbitrary film HDR or claim scene image parity.

`bash platform/mac-film-material-finish/verify.sh` builds temporary files and
compares 14,336 Metal cases against an independent scalar implementation of the
source equations. Cases cover material and part boundaries, UV detail, bath,
legacy/v2 wetness, protected surfaces and dusk. An M6 run measured maximum
absolute component error 0.00000036 and RMS 0.00000001. This is a formula and
fixture comparison, not an actual frame or Windows/Direct3D comparison.

`FilmSkyFinish.metal` separately ports `citySkyFinish`: the aircraft/transport,
banner, blimp, night-heron and bird material overrides, including the flag
that tells the normal calculation to reset its tangent-space sample. Run
`bash platform/mac-film-material-finish/verify_sky_finish.sh` to compare Metal
output with an independently structured scalar reference across all 42
material IDs and part IDs 0–250. One M6 run passed 10,542 combinations, including
808 normal resets, with zero observed float difference. The separate
normal/IBL fixture chains this override with source sky and diffuse terms; it
is not connected to the player. Original geometry and other lighting and
material behavior are still required.

`FilmStreetFinish.metal` ports the original tree, shrub, grove and street-lamp
base/ORM adjustments and the pole glow flag. Its 12-bit procedural hash is
sensitive to contraction and `fract` boundaries. A wired hardware comparison
on 2026-12-08 used the unmodified source functions in a compute shader compiled
with DXC `-O3` and D3D12 on the NVIDIA RTX 5080 Laptop GPU, against source-style Metal `dot`
with default optimization on the M6. All 4,096 hash values matched bit-for-bit;
20,480 fixture outputs across five surface modes had maximum material error
0.00000006 and identical glow flags. Both copies of the source HLSL had SHA-256
`9e427b34f2282beb381f6c9aa2d70ee411734185b1e368877c8a0e5f554304c6`.
An earlier non-contracted Metal version matched a scalar CPU hash but differed
from D3D by as much as 0.10655 in foliage color. Compiler/driver or hardware
changes can affect this sensitive hash; this is evidence for the tested devices,
not universal bitwise parity or an actual film frame. Probe sources and the
comparison script are in `d3d-compare/`.

`bash platform/mac-film-material-finish/verify_street_finish.sh` separately
checks 573,440 part/material/height/seed cases. It compares the GPU hash to an
independent CPU hash as a circular quantity, counts discontinuity wraps, then
checks the material calculation using the GPU hash. The M6 run found a maximum
circular CPU/GPU hash delta of 0.09570312 and 5,376 wraps across repeated
fixtures, and material error 0.00000012 when supplied the GPU hash. The CPU
hash comparison is therefore a broad sanity check, not pixel-parity evidence.
The IBL fixture includes
these surface adjustments; an actual player integration must also carry the
glow flag to the source emissive calculation.
