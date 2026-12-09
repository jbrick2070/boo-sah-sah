# Captured original-ray D3D12 replay

This isolated diagnostic compares one exported 640 × 360 M6 split-ray frame with the RTX's D3D12 rendering of the **same source shader draw subset**. It does not change the player, run the entire film, measure performance, or establish film parity. It reuses the validated source renderer's shader bindings and texture loader, constructs one DXR BLAS per source geometry ID, preserves instance ordering, material masks and transforms, and executes the captured sparse opaque/city draw list.

The primary replay uploads the captured Metal D32 input and uses strict `EQUAL` with depth writes disabled. A byte-identical depth readback is required to interpret the result. Cross-device raster precision or other differences can reduce common coverage; all shading metrics are restricted to pixels where *both* target-zero alpha values show coverage. In particular, an uncovered pixel is not evidence of matching or nonmatching shading. Slot 3 is diffuse radiance; slot 4 is specular radiance. Numerical results include p50/p95/p99 and maximum absolute per-channel differences on common pixels. Slot 5 compares the unpacked half-float guides, view depth, and protection flag. Counter values are source shader instrumentation, not frame timings.

An **optional separate diagnostic**, `BOO_D3D_PREPASS=1`, creates a native D3D depth prepass with those same sparse draws, then uses EQUAL and no depth writes for shading. This uses different depth than the Metal capture, omits other raster occluders, and has no cutout pixel shader in the diagnostic prepass. It is not an exact-input parity test. Both paths read source tensors and check all transferred input and source texture SHA-256 hashes.

## Run

A compatible M6 capture packet and the source-matched retained `PSRay.dxil` plus `provenance.json` are required; they are intentionally not committed because the raw packet is around 160 MiB. The packet is produced by the separate ray-profile capture, and the DXIL by `platform/mac-film-ray-query`. From the repository root, while RTX is available:

```sh
python3 platform/mac-film-d3d-replay/test_compare.py
BOO_D3D_PREPASS=1 platform/mac-film-d3d-replay/run-wired.sh "$PACKET_DIR" "$QUERY_DIR"
```

The script verifies the Windows hostname, keeps strict host-key checking, binds SSH and transfer to `en0` at `10.55.0.2` and contacts only `10.55.0.1`. It uses a scoped temporary directory on Windows and removes it on exit. Source shader files and DXIL must pass provenance checks; the Windows source texture set and transferred packet must match Mac SHA-256 values. Raw D3D outputs are removed from the temporary Mac workspace on a successful run; compact JSON, logs and previews remain there. If a run fails, the printed temporary directory may contain intermediate data and should be reviewed and removed when no longer useful. The preview panels are Metal, D3D and eight-times-amplified absolute difference, masked to common coverage; they are tone-mapped for inspection and are not quantitative reference images.

## Evidence

See [the 154-second captured test](evidence/2026-12-08-154s/README.md). The inputs and outputs are specific to that frame; a fresh packet is required to test any new renderer revision or timestamp.
