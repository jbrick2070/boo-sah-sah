# Generated city packets through the original shader

This isolated proof prepares **source-selected generated building modules** for
the original Metal `VSMain`/`PSMain`. It is not connected to the player or film
graph. It leaves generated glass and cutout materials and ray-only instances to
a future pass and uses the evaluator's existing camera, chunk/frustum selection,
LOD and detail-fade transforms. Its shader inputs use original texture assets,
neutral optional lights and a zero tensor field; geometry is drawn two-sided.
No neural caustics, city-light integration, scene sky, glass, particles or
production material routing is claimed.

`CityPacking` converts the evaluator's ordered city packets into flat temporary
vertex/index buffers, original shader instance records, and adjacent batches of
the same source submesh. It preserves original vertex/index content, draw order,
material, shader part and LOD flag, seed, and world transform. It rebases
indices and mesh-first-index entries for the flat buffers. The 112-byte instance
layout and inversion/conditioning rule are extracted directly from the Windows
renderer by `extract-instance.py`; `--check` rejects source drift. A bad range
or non-invertible transform clears the output and reports an error rather than
silently omitting geometry. The packing step is a temporary CPU copy, not a
frame-time optimization or an allocation strategy for a shipping backend.

Run with an already provenance-validated shader batch build. The optional second
argument retains the source packet and raw Metal capture files for the wired
Windows comparison; otherwise all outputs are temporary:

```sh
bash platform/mac-film-original-city/verify.sh <shader-batch-build> [capture-directory]
bash platform/mac-film-original-city/run-wired.sh <capture-directory> <shader-batch-parent>
```

The second command uses only the direct `en0` Ethernet link and key-only SSH.
It checks source shader hashes against the original DXC provenance, checks the
seven resident Windows textures against Mac SHA-256 values, compiles native
Windows DXIL from the same shader, and sends the exact packed geometry, scene,
kit constants and instances. `make-windows.py` narrowly adapts the shared
D3D12 fixture to read the saved kit constants; the Windows fixture draws each
instance individually. The remote workspace is temporary. `compare.py`
compares raw pre-bloom HDR and scene-distance outputs and retains maxima as well
as percentile error; its thresholds apply only to these specific fixtures. The
source shader build and metadata provenance procedure is described in
[the shader batch pilot](../mac-film-shader-batch/README.md).

On 2026-12-08 the CPU verification passed 18 cue/ray-selection cases and
28,926 visible packed instances, with 19,566 ray-only instances excluded. It
checks every packed source vertex reference, index order, transform/inverse,
material, seed, shader part, and batch coverage, plus malformed ranges,
singular matrices and glass/cutout fallback. At 30s in Taipei the fixture drew
3,336 instances in 89 batches; at 250s in Shenzhen it drew 954 instances in 46
batches. Both batched Metal outputs were **bit-identical** to separate Metal
draws of those same packets.

The same packets were replayed on the M6 and NVIDIA RTX 5080 Laptop GPU at
320×180. Coverage matched for every pixel in both comparisons. Differences are
linear HDR RGB / scene distance before any post-processing:

| Cue | Covered pixels | RGB mean / p99 / max | Distance mean / p99 / max | Pixels with RGB error > 0.05 |
| --- | ---: | --- | --- | ---: |
| Taipei 30s | 16,075 | 0.000153 / 0.000854 / 0.486 | 0.0000299 / 0.000565 / 0.00742 | 7 |
| Shenzhen 250s | 17,170 | 0.000172 / 0.00122 / 0.451 | 0.0000362 / 0.000183 / 0.0792 | 10 |

At Shenzhen, nine pixels exceeded 0.01 scene units of distance difference;
none did in Taipei. The large maxima and those pixel counts are retained rather
than treated as identical shading or proof of edge agreement. The small
[metric files](evidence/taipei.json) and [Shenzhen metrics](evidence/shenzhen.json)
are checked in with [packet and shader hashes](evidence/provenance.json); raw
captures and build products are temporary. The evidence tests two matched
packet sets and does not establish full Windows or Mac film parity, complete
material correctness, frame time, onscreen presentation or Windows regression
status.
