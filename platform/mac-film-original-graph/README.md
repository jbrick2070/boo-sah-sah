# Original opaque shader graph diagnostic

This is an **opt-in, incomplete diagnostic**, not the Mac film renderer. At
104–106 seconds only, it replaces the existing mesh pass with the eleven main
orchid packets from the shared source scene evaluator and runs the converted,
original Windows `VSMain`/`PSMain` shader in the film graph. It uses the
original BMESH and seven BTEX assets, source camera and transforms, and the
existing HDR, distance, depth, bloom and composite path. It deliberately omits
all other scene meshes and renders glass-class parts with the ordinary opaque
shader. It uses a zero neural field, neutral optional light inputs and no
production glass, cutout, motion history or ray passes. This is unsuitable as a
finished visual and is disabled by default.

The renderer loads a separate external `raster.metallib` and
`metal-bindings.json`. It requires the exact validated VSMain/PSMain resource
map from the shader batch and rejects missing, malformed or incompatible
metadata. A missing library or failed diagnostic uses the existing graph; an
encoding failure retains the normal orchid glass pass. The player’s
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
existing graph. The switch is developer-facing and has no player UI.

On this M6, the bridge's 105-second 320×180 offscreen output covered 3,729
pixels. It matched the retained wired Windows D3D12 fixture's coverage exactly;
linear HDR RGB absolute error mean/p99/max was 0.000286/0.00281/0.02295, and
scene distance error was 0.00000235/0.0000353/0.00201. Both Metal distance
targets matched. The graph test completed a 105-second GPU command and changed
51,592 final canvas pixels relative to the fallback, with cue boundaries and
missing-library fallback checked. Missing and malformed shader metadata also
fail the bridge setup safely. The D3D comparison is of the isolated pre-bloom
orchid draw, not the entire composed film graph. It does not establish visual
parity for the film, production lighting/glass, onscreen presentation or frame
time.
