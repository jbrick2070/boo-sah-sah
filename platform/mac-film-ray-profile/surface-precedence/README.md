# Coplanar material precedence on Metal and DXR

The Apple M6 and RTX 5080 Laptop GPU selected different materials for one
captured ray from the same coplanar triangle pair. Both GPUs selected the
same material on each of the five waterfront lift rays. Reversing instance
order preserved every result within each GPU. The test used native Metal
and DXR 1.1 inline queries, with the same FP32 world vertices and ray on both
GPUs. Each instance contained one triangle. The
[full-frame M6 trace](../diffuse-probe/README.md) uses the original multi-triangle
geometry and transforms.

| Geometry | Rays | Metal winner | DXR winner |
| --- | ---: | --- | --- |
| Ray-only city module 5, placement 4 | 1 | Material 16 | Material 5 |
| Shenzhen waterfront lift rail caps | 5 | 38, 11, 38, 11, 38 | 38, 11, 38, 11, 38 |

For the ray-only city pair, the isolated hits returned opposite distance
orderings across GPUs. Metal reported approximately 67.69058990 for
material 16 and 67.69059753 for material 5. DXR reported 67.69058990 and
67.69058228 respectively. The captured triangles occupy the same plane.
Both GPUs chose the smaller reported distance in the two-triangle fixture.
[Per-ray hits and FP32 distance bits](evidence/m6-rtx5080.json)

The source gives the two lift rail profiles in `buildCityLift` the same top
and bottom heights. `ModuleBuilder::finish` orders these submeshes by
material, so Windows draws material 38 after 11. Its opaque depth prepass
uses `LESS_EQUAL` and its opaque color pass uses `EQUAL`. At pixels where
both caps cover the sample and produce the same depth value, the later
opaque draw determines the raster color. The source has no explicit
nearest-hit material precedence for these caps or for the ray-only city
pair. [Lift geometry](../../../src/render/city_modules.cpp)
[Windows draw passes](../../../src/render/trilogy_renderer.cpp)

Moving only the second triangle by 0.0001 scene units in +Y made all six
isolated selections agree across GPUs and both instance orders. The
downward lift rays hit material 38 first and the upward city ray hit
material 16 first. The displacement belongs to the control fixture only.
Any change to the film geometry would need its own source-surface and
full-film validation. The reported walls and widespread flicker still
require presented playback checks.

Run on the M6 with the RTX 5080 host reachable over the direct Ethernet
link and its SSH host key already pinned. The runner reads the saved
full-frame trace, compiles native probes, writes the compact comparison,
and removes its temporary build files from both machines.

```sh
bash platform/mac-film-ray-profile/surface-precedence/run.sh /tmp/boo-surface-report
```
