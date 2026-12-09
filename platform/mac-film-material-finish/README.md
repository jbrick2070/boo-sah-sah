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
base/ORM adjustments and the pole glow flag. Its 12-bit procedural color hash
is sensitive to floating-point contraction: with the default GPU dot product,
one tested seed moved across the `fract` boundary and changed material color
substantially. The Metal implementation explicitly orders the scalar sum and
disables contraction to match the scalar CPU reference. This does not establish
that Direct3D uses identical seed colors; that still needs a Windows GPU
comparison. `bash platform/mac-film-material-finish/verify_street_finish.sh`
passed 573,440 source-equation fixtures across every 12-bit seed, part/material
and height boundaries; on one M6 run the maximum material error was 0.00000018
and the hash matched the CPU output. The isolated IBL fixture includes the
surface adjustments; an actual player integration must also carry the glow
flag to the source emissive calculation.
