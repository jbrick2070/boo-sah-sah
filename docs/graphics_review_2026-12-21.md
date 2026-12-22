# Graphics review, 21 December 2026

A full look at the film for 2.5.0, from 2560×1440 captures on an RTX 5080 Laptop at 145 film moments, before and after the changes, plus a read of the renderer and shaders. It follows [the 20 November review](graphics_review_2026-11-20.md). The next step, bigger and endless worlds, is planned in [infinite_worlds_plan.md](infinite_worlds_plan.md).

## What changed in 2.5.0

| Before | Now |
| --- | --- |
| The camera drifted gently or cut to inserts. The sets swapped in plain view at 1:40, 2:30 and 3:15 | One unbroken take from 1:30 to 3:27. Each set changes while the orchid's lip fills the frame. New flights with the kites, home over the gardens, and around Taipei 101 ([shot list](film_shot_list.md)) |
| Film grain printed a diagonal hatch: subtracting two shifted copies of the same noise gives only two values | Even, zero-mean grain from an integer hash, also used for the 10-bit dither |
| Zebra stripes covered the orchid's petals from 4:36 to 5:37 | Fine enamel growth lines over a glaze that warms towards the tips |
| Stage beams switched on and off at the act edges, and one washed out the picture when the camera crossed it | They fade up after 2:30 and down before 3:15, and the haze thins close to the lens |
| Street trees showed flat facets | Rounded crowns with the same vertex count |
| Puddles and paving tones slid across Taipei's streets as the city settled into the dawn window | The patterns move with the city |
| Bumps on procedural surfaces were lit upside down (inverted normal-map green channel) | Correct, except on facades, where the rooms behind the windows depend on the old sign and the effect is not visible |

The benchmark's six film moments keep a bit-identical camera, so protocol 4 still applies. The shading fixes above can still move a few pixels in those frames.

## What is strong

- The glass orchid in close-up, now the doorway between the acts.
- The dusk opening, the kites against the afterglow (4:00) and the space station (4:58).
- The tower orbit from 5:08 to 5:20, with the damper, the lit deck and the airliner crossing above the spire.
- The dawn bathroom, which still looks closest to a photograph.

## What still holds it back, most visible first

1. **The ground between buildings is dark and empty.** Any aerial view shows it (3:45, 4:35, 5:16). It needs lit side streets, courtyards, parked cars, low roofs and hedges. Cheap geometry, no new textures.
2. **Towers are boxes with window grids.** Setbacks, crowns, balconies, plant rooms and corner treatments matter more than new materials, because the flights now pass close to them.
3. **Noise where nothing denoises.** Wall shade at 5:52 and out-of-focus highlights at 0:47 speckle when Ray Reconstruction is unavailable. A small spatial filter on the ambient and penumbra terms would help every card without it.
4. **The birds are pure black.** Right against the sky, but they need a rim of sky light and a feather pattern now that the camera flies among them.
5. **The pool's light panels** (1:47 to 1:54) are flat and hard-edged where they meet the stone.
6. **Edges at 0:04** alias on the banner pole and planter against the sun.

## The November list, scored

| # | Upgrade | State |
| --- | --- | --- |
| 1 | Neon and media walls | Partly: shop lightboxes, tenant signs and LED media facades. No blade signs |
| 2 | Rain and wetness | Partly: wetness, puddles, rivulets on glass. No city-wide rain |
| 3 | Flowing water | Mostly missing: ripples, rain rings and boat wakes. No waves or current |
| 4 | Traffic and drones | Partly: 22 modelled vehicles on Shenzhen's waterfront, boats, jets and air taxis. Taipei's cars are painted by the shader, and the courier is the only drone |
| 5 | Froxel fog | Done |
| 6 | Crowds | Not started |
| 7 | Cloth | Partly: the banner and canopy are baked simulations |
| 8 | Reactive particles | Not started: still a function of time |
| 9 | Holograms | Not started |
| 10 | Detail density | Partly: scanned height relief from Showcase up. No detail normals or decals |
| 11 | Neural posters | Partly: the decoder ships, unique posters do not |
| 12 | Motion blur | Not started. The new flights would gain the most from it |
| 13 | Post finishing | Mostly done: six-level bloom and a grade per act. No lens dirt or oval bokeh |
| 14 | Explore debris | Test rig only (PhysX) |

## Recommended order

| Step | Why | Size |
| --- | --- | --- |
| Camera motion blur from the existing motion vectors | Makes the flights feel filmed. Off with Reduced Motion | Small |
| Fill the ground: side streets, parked cars, low roofs | Fixes the weakest part of every aerial shot | Medium |
| Real car meshes within about 80 m | The Taipei flights pass right over the painted ones | Medium |
| Tower variety kit | Shared with the endless city | Medium |
| Weld the meshes | Vertices are three times the triangle count. Frees memory and package space for all of the above | Small |

The Store package has almost no headroom (about 507 of our 508 MB limit), so new content should be procedural or replace something. Shader databases are 210 MB of it, audio 104 MB, textures 80 MB, DLSS 53 MB and meshes 28 MB.
