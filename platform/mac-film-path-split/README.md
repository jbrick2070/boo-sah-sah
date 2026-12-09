# Diffuse-IBL replacement experiment

This standalone prototype separates the authored diffuse-IBL calculation from
other lighting and replaces or blends its **irradiance**, rather than adding a
second ambient contribution. It is not connected to the player or graph.
`FilmPathIrradiance` emits RGB irradiance and a validity mask for the original
orchid/cathedral snapshot at 48 seconds. Unsupported times return `nil` so a
caller can retain baseline IBL. Pixels whose original-snapshot intersection
does not agree with scene distance have a zero validity mask.

`filmReplaceDiffuseIbl` evaluates the relevant original equations from
`assets/shaders/m2_mesh.hlsl`:

- `diffIrr = lerp(baseIrr, min(pathIrr, 12), pathWeight)` when the path is valid
  and `pathWeight > 0`; otherwise it keeps `baseIrr`.
- `kd = (1 - f0) * (1 - metallic)` and the diffuse-IBL contribution is
  `kd * base * diffIrr * diffOcclusion`.
- Material 20 additionally receives `stageTrim * diffIrr * diffOcclusion`, the
  irradiance-dependent portion of the original sheen term. Independent sun and
  stage contributions must remain in the caller's other lighting.

The direct and emissive inputs are carried unchanged, while other independent
light contributions are supplied separately. Thus the tested opaque,
pre-post-lighting response replaces the IBL contribution rather than adding to
it. Inputs such as `baseIrr`, `f0`, base, metalness, occlusion, stageTrim and
`pathWeight` must come from the original material evaluation; this standalone
test supplies controlled fixtures. The included `filmPathWeight` helper ports
the source's material, part, act, alpha-cutout, metallic, path-level and AOV
gates, plus its distance fade and temporal multiplier. A caller must evaluate it
using the same surface and material values as the source lighting pass. The
helper is not yet connected to that pass or to ray dispatch. This is an equation-level
prototype, not full source or image parity: the current graph does not expose
those terms, and the path irradiance omits the procedural sky, emission,
clouds, alpha cutouts, many meshes and animation. Glass and later nonlinear
material effects need their own source-correct integration; a generic post-pass
cannot safely recover them. The real shader also includes effects such as feather
scatter, specular IBL and practical light; those must remain in the appropriate
separate terms, not be discarded or duplicated.

Run `bash platform/mac-film-path-split/verify.sh`. It builds an actual Metal
ray-traced 48-second irradiance/mask image using original meshes and material
textures, then feeds those pixels into a split-light test with independently
specified fixture terms. The GPU output is compared against a separate scalar
CPU implementation of the source equations. One M6 run checked 57,600 pixels,
including 30,378 valid and 27,222 masked paths, 818 irradiance-cap cases, 8,229
material-20 sheen cases and 14,400 zero-weight cases. Maximum difference was
0.00000048; direct and emission were bit-identical. A closer-depth strip must
have a zero mask. Synthetic high irradiance values exercise the `12` cap.
The path irradiance is independently exercised in the source probe, but its
full source radiance is not yet independently verified against Windows.

The eligibility helper also runs 75,264 GPU cases against a separate scalar
reference, covering all 42 material IDs, the act-2 material-9 exclusion,
dynamic-marble boundaries, cutouts, AOV and path-level gates, the 0.98
metalness threshold, both temporal controls, and the 150–230 distance fade.
An M6 run matched the reference exactly. This verifies the rules, not whether
the unfinished film graph supplies the necessary source material values.

The split-only buffer compute measured 0.0606 ms p95 at 320×180 in one run;
this is neither a 1440p measurement nor a full-frame cost. The existing partial
path prototype measured 5.33 ms p95 at 1440p including a depth fixture, but its
numbers cannot be combined into a full-graph result. Builds and outputs are
temporary. The component reuses a private output texture; calls and consumers
must use the initialization queue serially. No shared graph, mesh or player
files are changed.

The 48-second ray geometry in this experiment predates the main-orchid motion
port and does not match the current raster pose or planter instances. It must
not be integrated into the current film graph without replacing and validating
that snapshot.
