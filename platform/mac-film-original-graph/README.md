# Original opaque shader graph diagnostic

This is an **opt-in, incomplete source opaque overlay**, not the Mac film
renderer. In the Shanghai insert (82–90s), sanctuary (90–245s), Shenzhen
(245–275s) and dawn (335.5–360s) routes, the existing mesh pass runs first.
For the validated Taipei reflecting-pool submesh, the fallback pool is omitted
only after its matching source packet is available; an encode failure restarts
the whole frame with the neutral fallback. The overlay then draws resolved,
source-selected authored BMESH packets with
original `VSMain`/`PSMain` into the same HDR, distance and depth targets. The
existing scene snapshots and glass pass run afterward. Other intervals keep the
existing renderer: the procedural Taipei background includes geometry that
this overlay cannot yet depth-test against correctly. The switch is off by
default.

Materials 3, 4, 18, 35 and 40, cutouts 29 and 36, missing/singular transforms,
generated city modules and geometry absent from the source evaluator are left
to the existing graph. Their current renderer is itself incomplete. Other original
packets and the old pass can overlap; shared depth reduces visible conflicts but
does not establish matching occlusion or pass-order parity. The overlay uses the graph-provided tensor field when available, with zero
as its fallback. In this graph, the original source wetness-v2 branch is
active on non-Lite non-orbital source draws, matching the ordinary Windows
raster condition. This also affects procedural building windows. Set
`BOO_ORIGINAL_WETNESS=0` to disable it for diagnostics. Original practical-light
inputs remain zero unless `BOO_ORIGINAL_PRACTICAL_LIGHTS=1` is set. That
optional path validates and binds the original static city-light and lookup
tables, then enables the source lighting bit only for eligible raster draws.
Its status distinguishes active, ready, off and fallback; original rays retain
the source raster while those lights are active. A valid shared director scene is used when supplied;
otherwise source draws use their existing fallback constants. The [separate glass switch](../mac-film-original-glass/README.md)
can replace the existing orchid and dawn glass passes. Source opaque shading
alone does not establish path tracing or complete scene parity.

The renderer loads a separate external `raster.metallib` and
`metal-bindings.json`. It requires the exact validated VSMain/PSMain resource
map from the shader batch and rejects missing, malformed or incompatible
metadata. A missing library or failed overlay uses the existing graph; the normal
orchid and dawn glass passes remain selected when available. The player’s
Technologies panel reports configured, encoded, inactive or fallback status;
encoded is not a claim that this particular pass completed on the GPU.

## Prepare and verify

`mac-film-shader-batch/run-wired.sh` builds the source shaders over the direct
Ethernet link and reports its temporary output directory. It checks the source
and manifest hashes and the DXC SPIR-V hashes, reflects the resource ABI,
builds the Metal library and runs its offscreen fixtures. It also makes the
D3D12 comparison captures in its `build` folder. Alternatively, given its
retained `out` folder, reproduce the validated Metal shader build offline:

```sh
bash platform/mac-film-original-graph/prepare-shaders.sh <dxc-out-dir> <new-build-dir>
```

The build must use the same checked-out shader sources and manifest as the DXC
output; the batch verifier rejects hash mismatches. The diagnostic loads the
provided artifacts and validates the resource ABI, but does not independently
attest their source hashes at runtime. Preserve the verifier output with the
artifacts if provenance is required. Build artifacts are not checked into Git.

To compare the actual bridge against the wired D3D fixture, pass the batch
`build` directory containing its D3D output files:

```sh
bash platform/mac-film-original-graph/verify.sh <batch-build-dir>
BOO_TEST_ORIGINAL_OPAQUE_DIR=<batch-build-dir> bash platform/mac-film-integration/verify.sh
```

To opt in for a separate experimental player build, run its executable with
`BOO_ORIGINAL_OPAQUE_DIR=<batch-build-dir>`. Do not point the setting at the
ordinary verified Taipei prototype. Remove the setting to return to the
existing graph. The switch is developer-facing and has no player UI. An additional `BOO_ORIGINAL_CITY=1` switch enables
the [experimental source city overlay](../mac-film-original-city/README.md).

On this M6, five offscreen source evaluations at 320×180 selected 40, 100,
134, 96 and 74 opaque packets at 86, 105, 175, 250 and 350 seconds. Every
count matched the evaluator after filtering glass, cutouts and unresolved or
singular transforms. The five frames retained 0, 21, 21, 1 and 12 glass
packets and 0, 2, 10, 0 and 2 cutouts for the existing path; no source
transforms were unresolved. Each Metal draw completed with finite distances
and matching scene and DoF distance outputs.

The real graph completed at all five cues with the overlay enabled. At
81 and 275 seconds it remained inactive and its output matched the ordinary
graph. At 86, 105, 175, 250, 335.5 and 350 seconds its output differed from
the fallback by 33,729, 41,334, 44,591, 49,519, 43,988 and 53,634 canvas
pixels respectively. The 105/175 orchid and 350 dawn glass passes remained
active. Missing-shader fallback matched the ordinary graph at 105 seconds.
These are routing and rendering checks, not image-quality comparisons.

The prior 105-second single-orchid fixture is retained separately as an ABI
regression. It intentionally renders all eleven orchid submeshes through opaque
PSMain, including glass; it is **not** the new overlay's material selection.
Its 3,729 covered pixels matched the wired Windows D3D12 fixture's coverage;
linear HDR RGB absolute error mean/p99/max was 0.000286/0.00281/0.02295 and
scene-distance error was 0.00000235/0.0000353/0.00201. These D3D results do
not compare the other authored meshes or the composed graph. No whole-film
visual parity, onscreen presentation or performance claim follows.

The [reflecting-pool comparison](evidence/reflecting-pool/README.md) records a seven-cue offscreen test and the remaining provenance limits.
