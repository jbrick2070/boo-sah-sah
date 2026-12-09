# Original generated vehicles in the Metal ray scene

This optional geometry provider adds the source-generated rigid aircraft and mechanical lifts to the existing film ray atlas. The baseline evaluator already supplies authored city and hero meshes, the surveyed Taipei basin, its animated damper, and camera-selected visible and ray-only city modules. It does not need a second copy of those meshes.

The provider calls the shared Windows builders in `src/render/city_modules.cpp`. It includes the three cities' airliners, Taipei's second airliner and courier drone, the localized Taipei blimp, the Shenzhen relay with receiver and hose, the Shanghai police helicopter with independent main rotor and tail fan, and the Taipei observatory and Shenzhen waterfront lift pairs. The corridor switch controls extra aircraft over Shanghai and Taipei. The source's Shenzhen corridor pods are raster-only and do not enter the TLAS.

## Seven-act coverage

The samples in this table use canonical full-film time, the original English sign geometry and enabled corridor jets. Counts are generated submesh instances. They do not represent pixel coverage.

| Source act | Sample | Generated instances | What the sample exercises |
|---|---:|---:|---|
| Taipei Intro, 0–45 s | 30 s | 24 | Two Taipei airliners, courier and observatory lift. The source keeps the blimp out of the opening. |
| Mirror Intelligence, 45–100 s | 48 / 86 s | 29 / 19 | The blimp joins Taipei. The river insert routes to Shanghai's airliner, corridor jet, police cabin, main rotor and tail fan. |
| Neural Velvet, 100–150 s | 105 s | 29 | Taipei aircraft, blimp and lift share the atlas with the orchid and city packets. |
| Madame N, 150–195 s | 175 s | 29 | The same generated group remains active alongside the existing baked iris and foliage. |
| Particle Mutiny, 195–245 s | 210 s | 29 | The generated group remains in the combined ray scene through this act. |
| Signal Hijack, 245–275 s | 250 s | 25 | Shenzhen airliner, relay body, receiver, hose and waterfront lift. The authored eVTOL is already in the base catalog. |
| Silicon Rebellion, 275–360 s | 280 / 310 / 350 s | 29 / 34 / 0 | Taipei returns. The Crown Orbit adds the Songshan corridor jet. The orbital insert is empty. The source switches off aircraft at 335.5 s and removes the remaining lift geometry at the dawn-alcove cut. |

For source geometry and routing, see `src/render/trilogy_renderer.cpp` (`isPartActiveInShow`, `transform`, initial kit construction and the two airliner emission sites) and `include/boo/m1_scene.hpp` (`isAirspaceCorridorsActive`). The [generated transform branches](VehiclePose.inc) preserve source arithmetic, including motion scaling, reduced flash, river time and both rotor pivots. The verification script checks the extraction against the checkout and compares emitted matrices with the complete independently compiled Windows transform method.

## Prepare and consume

Create a provider off the render thread with `makeFilmVehicles(languageTag, enableCorridorJets, error)`. Language selection goes through the original sign catalog, which falls back to English for an unknown tag. Choose the actual source language and switch values for the run. The provider is immutable, so a change of sign geometry or corridor configuration needs a new provider and matching atlas/coordinator.

Pass the provider to the additional `Atlas::create` or `Coordinator::create` overload. With the coordinator, request `Coverage::CatalogWithGeneratedGeometry`. With the atlas, supply the current frame, camera and aspect. The worker evaluates the base and generated packets for that sample, uploads each mesh once, and builds each selected submesh BLAS lazily. The two Taipei airliner instances and the extra corridor instance share their source BLAS. A TLAS hit carries an index into the same instance table as the shader. Generated origins have `generated == true`, and their mesh/submesh indices belong to the provider table. A generated actor’s material, seed, part and world transform use the existing shader ABI. Base authored and city origin ordering is preserved; generated instances follow them.

A caller using the evaluation-only overload must explicitly provide the matching generated packet list. An empty explicit list is useful for diagnostic comparisons. Calling the old evaluation-only overload on a provider-equipped atlas returns an error, so missing frame inputs cannot silently drop every aircraft. Existing callers without a provider keep their prior behavior. Full film coverage remains a separate, unsupported demand.

## Hardware checks

```sh
bash platform/mac-film-ray-vehicles/verify.sh /path/to/ray-work/out
```

The optional path supplies the previously compiled original ambient shader and reflected slots. Omitting it still runs the native hardware-ray and source tests. The script writes no large evidence into the checkout.

[Apple M6 results](evidence/m6.txt) cover the ten samples above plus selection checks around cue and insert boundaries. The harness validates all generated indexed vertices, triangles, actor IDs, and matrices, checks a backward seek and confirms origin IDs in the combined scene. It traces every active generated submesh in the sampled combined scenes, then tests 63 distinct part/material/actor combinations in isolation with a closest-triangle double-precision CPU oracle and a wrong-mask control. The Shanghai rotor and fan were also tested with a changed sample, reduced flash and motion. The sign test confirms that English and Traditional Chinese create different blimp geometry.

At 86 s the original converted ambient shader consumed all 59 combined instances. Its 18 hits and 46 misses agreed with a separate native traversal using the same ray minimum and maximum distances. The maximum ambient weight difference was below 0.000001. No fresh RTX comparison or rendered image of these generated objects was produced here.

The English fixture increases the shared vertex/index/offset buffers from 152,432,404 to 154,163,896 bytes, an additional 1.65 MiB. CPU meshes, per-frame instances, BLAS/TLAS and scratch are extra. The test makes no performance or live-playback claim. These counts precede the later city-motion addition below.

## Source vessel and buoy ray coverage

The `makeFilmVehicles(languageTag, enableCorridorJets, includeCityMotion, error)` overload optionally includes the original solid Shanghai vessel, Shenzhen patrol craft and port/starboard buoy meshes. The provider evaluates them using the exact frame, camera and viewport aspect supplied to the atlas, matching the original raster packet transforms, actor IDs, materials and masks. A camera-free provider call is rejected when this option is enabled. The original overload preserves its prior behavior. Wakes and far traffic remain raster-only, as in the source.

The opt-in graph enables this coverage only when source city motion is ready. The original ray pass intersects these solids, while the vessel and buoy primary surfaces remain raster. If matching raster preparation fails, the graph invalidates and skips the ray pass to prevent invisible ray-only geometry; it can recover on a later valid frame. The original practical-light compatibility fallback remains in place. Other geometry remains outside this partial ray scene; this is not complete ray or path coverage.

[City-motion hardware evidence](evidence/city-motion.txt) records the exact source-packet comparisons, camera/cue controls and isolated GPU ray tests. It does not claim live-playback performance.

## Still outside this provider

The remaining ray-scene gaps include procedural birds and wing poses, parcel hardware and the winch, loose orchid petals, the opening banner, deforming cloth and live physics bodies. Model geometry that deforms requires a vertex update and the corresponding BLAS rebuild/refit before publication. The rigid provider only changes instance transforms. Source raster-only wakes, far traffic capsules, airspace pods, media façades, rooftop strobes and horizon sectors should stay outside the TLAS. This fixture does not supply missing lighting, denoising, or the graph-wide mapping between raster draw IDs and ray-hit IDs.
