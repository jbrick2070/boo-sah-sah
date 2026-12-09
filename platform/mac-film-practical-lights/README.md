# Original practical city light inputs

This module prepares the original Windows source's static practical-light table
and three 32×32 lookup grids from the Mac scene catalog. It calls the shared
`buildCityPracticalLights` implementation rather than approximating light
positions or intensities. With the current assets it produces 128 lights:
64 Taipei, 36 Shanghai and 28 Shenzhen; the grid has 3,084 32-bit words. The
48-byte light structure and packed grid follow `city_lights.hlsli`.

`PracticalLights` validates the table, all per-set ranges and packed indices,
finite light coordinates and grid headers before returning it. Incomplete
catalog preparation and invalid tables fail atomically. `MetalLights` creates
immutable-in-practice shared Metal buffers after validation; an owner keeps the
buffers alive, and default command buffers retain encoded resources. The flag
predicate enables only a non-Lite, lamps-on, non-orbital, non-AOV raster scene
whose selected city has lights. Ray, path and benchmark-dependent flags fail
closed until their own matching resource bindings are verified. A caller must
bind both buffers before enabling bit 23 and must leave the flag off on any
failure. `BOO_ORIGINAL_PRACTICAL_LIGHTS=1` requests these buffers for the
opt-in source raster graph; its default is off. The Technologies status reports
the source pass as active, off, ready or fallback and does not assert separate
GPU completion. This does not establish full-scene illumination or playback
performance. When practicals are requested and ready, the current original-ray
prefetch declines conservatively, and an active source practical pass prevents
ray replacement until matching ray light bindings are verified.

```sh
bash platform/mac-film-practical-lights/verify.sh
```

The verifier independently reloads the original meshes and follows the source
unit-test preparation path, requiring byte-identical light records and cells
against the catalog path. It exercises malformed tables, a missing basin, source
flag gates and a complete GPU readback after dropping the owner. These checks
cover data integrity, not full scene illumination or frame time. An isolated
[real-shader on/off image probe](evidence/README.md) records that lights made
the 250-second RGB error slightly larger against the retained, incompletely
characterized Windows reference; it is not an image-quality or parity claim.

Wetness-v2 does not require an extra wetness texture in this source raster
shader: its material and window calculations use the already validated source
material textures, tensor, scene constants and existing sampler bindings.
Other effects such as practical-light fog, wet ray tracing, local probes and
material inputs are separately unverified.
