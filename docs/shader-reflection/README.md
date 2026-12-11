# Film Shader Reflection JSONs
Generated with `spirv-cross --reflect` from DXC SPIR-V outputs (`-fvk-use-dx-layout`).
Regenerate after HLSL changes:
`bash platform/mac-taipei/fetch-spv.sh`
`for s in m2-mesh-vs m2-depth-cutout-ps m2-mesh-ps m2-mesh-glass-ps m2-mesh-cutout-ps m2-sky-vs m2-sky-ps m2-facade-ps particles-compute particles-vertex particles-fragment present-fragment; do spirv-cross platform/mac-taipei/.build/$s.spv --reflect --output docs/shader-reflection/$s.json; done`
C++ structs that must match reflected cbuffer layouts:
- `type.Scene` (160 B, `b0`): `SceneConstants` (`src/render/trilogy_renderer.cpp:274`)
- `type.Draw` (20 B, `b1`): 5 root 32-bit constants (`districtKit[4]` + `instanceBase`, `src/render/trilogy_renderer.cpp:4100`)
- `type.M1SceneCB` (112 B, `b0`) & `type.RotorWashCB` (112 B, `b1`): `GpuM1SceneConstants` (`src/render/m1_taipei_slice.cpp:112`) & `GpuRotorWashConstants` (`:133`)
- `type.M1PresentCB` (512 B, `b0`): `GpuM1PresentConstants` (`src/render/m1_taipei_slice.cpp:288`)
