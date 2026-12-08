# Experimental city layout and Metal batches

This isolated module reuses the original `appendCityModules` generator for the
Shenzhen and Taipei source kits, retains the compacted authored meshes returned
by that generator, and ports the original chunk/frustum selection, distance LOD,
detail fade and composed placement transforms. The upstream generator does not
generate city modules for Shanghai; its authored mesh is retained unchanged.

Compile `src/render/city_modules.cpp` on Apple clang with `-ffp-contract=off`.
On this M6 the default contraction produced 776 Shenzhen placements instead of
the source's expected 777; disabling contraction restored 777. Taipei produced
4,207 in either case. A comparison against a temporary MSVC `/fp:precise` helper
on the wired Windows machine matched all 4,984 ordered placement identities,
module IDs and chunk IDs; the maximum absolute difference across 16 float
transform/bounds fields was 0.00000334. The same source file SHA-256 was
`427ae5d83b38a280b4357de2146b09c6cd7678305de831e91d21021521ccaa27` on both
machines. The comparison does not prove pixel parity or identical culling at all
possible camera positions.

Run these from the repository root:

```sh
bash platform/mac-film-city/verify-cpu.sh
bash platform/mac-film-city/verify-gpu.sh /tmp/boo-city.png
```

The CPU verifier checks the source placement counts, preserved hero geometry,
compacted meshes, LOD thresholds, deterministic selection and detail-fade
anchors. The GPU verifier renders the original generated geometry at Taipei 12s
and Shenzhen 250s in a diagnostic palette, batches instances by prototype and
submesh, checks a known transform against GPU readback, and writes a second
image with `.shenzhen.png` appended. It checks geometry and buffer plumbing,
not the original city materials or lighting. Both use temporary build folders.

`dump_placements.cpp` emits the comparable ordered placement CSV using the
shared original loaders and generator. The compressed dumps used above are in
`evidence/` and can be rechecked without a Windows connection:

```sh
python3 platform/mac-film-city/compare_placements.py \
  platform/mac-film-city/evidence/mac.csv.gz platform/mac-film-city/evidence/windows.csv.gz
```

The comparison checks identity fields, chunks and float deltas. A fresh Windows comparison
requires a Windows compiler and the same original asset files; do not modify
the original checkout to produce it.

## Experimental film integration and limits

`FilmMeshRenderer` now draws the compacted Taipei and Shenzhen kits with the
selected original city modules, batched by prototype and submesh into the same
HDR, scene-distance and depth pass as the other experimental film meshes. It
uses the original albedo, normal and ORMT arrays through the existing partial
material shader. Per-instance normals use inverse-transpose transforms. The
Shanghai insert and orbital cutaway do not select these modules. Scene bit 512
is a diagnostic switch to disable city modules for image comparisons.

On the M6 at 640x360, the mesh verifier selected 980 placements / 1,553
submesh instances in 65 batches at 12s Taipei, changing 32,529 pixels against
the same compacted kit with modules disabled. At 250s Shenzhen it selected
431 / 954 in 46 batches, changing 22,258 pixels. One sample of mesh-encoding
CPU time was 0.189 ms and 0.115 ms respectively; these are not full-frame
measurements. The verifier checks compacted index counts, act exclusions,
source selection counts, pixel differences, and a GPU nonuniform-scale normal
reference. One run observed one differing pixel between identical captures;
the test permits up to 100 changed pixels out of 230,400 rather than asserting
bitwise deterministic city rasterization.

The full graph verified shared scene depth and the opt-in partial ray-shadow
foreground preservation. At 48s, after three warmups, 30 serial 1440p offscreen
GPU frames measured 12.58 ms median / 12.61 ms p95 without the partial shadow
pass and 13.64 / 13.71 ms with it. This GPU-only result is one scene and does
not establish 60 fps end-to-end playback or performance across the film.

The partial ray-shadow acceleration structure still contains only orchid and
cathedral geometry, so city modules do not cast or receive those ray-traced
shadows. The standalone `CityMetalRenderer` remains a diagnostic palette pass.
The integrated material is also incomplete: original city facade effects,
additional lighting, skies, atmosphere, moving vehicles and scene-specific
features are not yet ported. Compare full city images with Windows reference
captures and measure actual playback before claiming visual or performance
parity. The source selector exposes ray-only candidates, which are not yet used
by the integrated city pass.
