# Endless worlds: plan

Status: proposal, 21 December 2026. Nothing here is built. It needs Jeffrey's decision on the pilot in step 3 before any credits are spent.

## The idea

Fly past the edge of Taipei and the city keeps going. Every place is computed from its coordinates and a seed, so the same spot always looks the same, nothing has to be downloaded, and a link can take someone to an exact rooftop. The film stays as it is; endless worlds are for Explore (`F`), and later for portals (`Ctrl+L`).

## What we already have

- **Seeded placement.** `city_modules.cpp` already picks buildings, trees, lamps and awnings with an integer hash of their position (`mixBits`, `plantStreets`, the `parkland` lattice). That is the core of an endless generator.
- **Chunks.** Placements are already grouped into 44 m cells, and the renderer skips cells outside the view (`trilogy_renderer.cpp`, `chunks`).
- **Instanced modules.** Buildings are assembled from shared pieces, so more city costs instances, not memory.
- **Camera-relative drawing** of chunk centres, which large coordinates need.

What is missing: generation happens once at startup over a fixed area, the ray-tracing scene is rebuilt from every instance each frame, and there is no coarse version of a distant block.

## Steps

| Step | Result | Done when |
| --- | --- | --- |
| 1. Weld the meshes and add a tower variety kit | Room in memory and package, fewer identical towers | Vertex count down by at least half with identical film captures apart from the new towers |
| 2. Make generation per cell | `generateCell(world seed, x, z)` replaces the startup pass for Explore | The same cell is byte-identical whatever order cells are visited in; the film's Taipei does not change |
| 3. Meshy pilot: six hero pieces | Temples, a night-market stall row, a scooter, a rooftop water tank, a footbridge, a banyan | See the costs below |
| 4. Stream cells on a worker thread | Rings of near, middle and far detail around the camera, with a fixed budget | Ten minutes of flight in one direction with flat memory and no frame over 25 ms on the RTX 4060 |
| 5. Ray tracing at scale | Full geometry near the camera, simple blocks beyond, and a refit instead of a rebuild when nothing changed | Ray-tracing setup under 1 ms on the RTX 4060 |
| 6. Biomes and landmarks | Harbour, mountain temple, night market, tea terraces, each a rule set over the same generator | Five kilometres of travel crosses at least three |
| 7. Places you can share | A `world seed + position` code, openable through the existing portal | The same code shows the same view on two PCs |

Work graphs with mesh nodes can generate detail on the GPU itself and suit step 4 later. They need recent hardware, so the ordinary compute and instancing path comes first. Background: [GPUOpen on mesh nodes](https://gpuopen.com/learn/work_graphs_mesh_nodes/work_graphs_mesh_nodes-procedural_generation/), [the accompanying paper](https://gpuopen.com/download/Real-Time_Procedural_Generation_with_GPU_Work_Graphs-GPUOpen_preprint.pdf), [Microsoft's announcement](https://devblogs.microsoft.com/directx/d3d12-mesh-nodes-in-work-graphs/), and [an earlier paper on infinite cities](https://arbook.icg.tugraz.at/schmalstieg/Schmalstieg_268.pdf).

## Models: Meshy

Use it for hero pieces a viewer flies up to, not for buildings, which the generator does better and for free.

- Balance on 21 December: 2,223 credits.
- Model: `meshy-t2.5` with a face-count target, since these are real-time assets. 5 credits for the shape alone, 15 with a texture.
- **Pilot: six pieces, two attempts each, shape only first: 60 credits.** Then texture the best six: at most 90 more (six new textured runs at 15). Ceiling 150 credits.
- Accept a piece only if it holds up at 1440p from 2 m, stays under 15,000 triangles, tiles or stands alone cleanly, and adds under 1 MB to the package.
- Check Meshy's licence terms for the account's plan before shipping anything it made. They have not been verified yet.
- Meshy's local connector stops working on 15 March 2027. The replacement is its hosted server, `https://mcp.meshy.ai/mcp`.

## Textures: Tatami

Tests in December showed what it is good for. With 1024-pixel inputs its **height** maps are useful: they matched the scanned originals best on pavers (correlation 0.61) and travertine (0.50). Its normal and occlusion maps were weak, and oak failed. So:

- Keep Poly Haven scans wherever one exists.
- Use Tatami for height only, on surfaces with no scan: temple roof tiles, painted shutters, market tarpaulin, mossy stone.
- Derive normals from the height ourselves, so both agree.

## Package size

The Store build is about 507 MB against our own 508 MB limit. Steps 1 and 2 shrink or add nothing. If the Meshy pieces and new biomes outgrow that, offer worlds as optional downloads through Demo-Verse instead of growing the film.

## Decisions for Jeffrey

1. Start the pilot, up to 150 Meshy credits?
2. First biome after the city: night market or mountain temple?
