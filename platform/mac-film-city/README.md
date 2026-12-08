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

## Integration still required

- The current experimental film renderer draws the unmodified Taipei and
  Shenzhen authored kits. It must use the compacted `Scene::taipei` and
  `Scene::shenzhen` meshes together with these generated modules. Drawing the
  modules on top of the unmodified kits would duplicate buildings.
- `CityMetalRenderer` currently draws an isolated diagnostic pass with its own
  depth buffer. It does not load original material textures, write film HDR or
  linear distance, share the film depth, or integrate with ray tracing. Its
  small offscreen GPU timing is not film performance.
- The CPU selector exposes ray-only candidates but the diagnostic renderer
  draws visible instances only. The original renderer also applies additional
  city lighting, skies, atmosphere, moving vehicles and scene-specific effects.
- Compare actual city frames against Windows reference captures and profile the
  whole scene on the M6 before choosing a quality or frame-rate default.
