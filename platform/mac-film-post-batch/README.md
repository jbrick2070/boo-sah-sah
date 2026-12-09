# Original full-film post shader comparison

This isolated fixture compiles the current checkout's original Windows post
shaders through the same DXC profiles and stage defines selected by CMake, then
translates their SPIR-V to Metal. It compares identical offscreen inputs on the
M6 Metal GPU and the wired Windows D3D12 hardware adapter. It does not alter or
launch either player, the verified Taipei prototype, or the existing film graph.

The full-film renderer uses the `m1_taipei_slice.hlsl` bloom and composite
family also used by the Taipei preview. The five compiled entries are the
source fullscreen vertex (`m0_test_visual.hlsl`), bloom downsample, bloom
upsample, composite vertex and composite fragment. Source, SPIR-V and linked
Metal library hashes are checked. Reflection validates the 32-byte bloom and
112-byte composite constant buffers and member offsets, as well as the actual
Metal resource slots. The temporary Windows copy of the shader inputs is
hash-checked before the native Direct3D compiler uses it.

Run the complete check on the active M6 with the direct Windows Ethernet link:

```sh
bash platform/mac-film-post-batch/verify-wired.sh
```

The helper requires the existing key-only `10.55.0.2` to `10.55.0.1` connection,
Windows DXC and C++ Build Tools, SPIRV-Cross, and Xcode/Metal. It does not use
Wi-Fi, a password, or another Mac. Its private temporary build and Windows
folder are removed after the run. The same work can be run in stages with
`compile-wired.sh`, `run-wired.sh <build>`, and `compare-preview.sh <build>`;
the first two print their temporary output locations when invoked separately.

The seven independent passes share byte-identical synthetic RGBA16F HDR,
R32F depth, and 112-byte constants on both backends. The HDR contains a
high-intensity feature and gradients, and depth has a foreground/background
step. They exercise first and later bloom downsample, bloom upsample, the
source additive upsample blend (RGB one/one, alpha one/zero), film composite
with autofocus/DoF and lens effects, film composite without those flags, and
an AOV mode. The output format is RGBA16F; the comparator checks finite values,
alpha, branch controls, RGB errors and fixed fixture limits. It checks each
backend's branch controls separately. The bloom shader uses a 32×18 target;
the others use 64×36. This is a stage fixture rather than a full-resolution
scene, and the bloom inputs and fixed grade are synthetic.

On December 8, 2026, DXC 1.10.2611.19, SPIRV-Cross 1.4.363.0 and Apple
metalfe 32023.922.4 produced the following results against the RTX 5080 Laptop
GPU. Values are absolute RGB differences after RGBA16F output; the full
[comparison](evidence/comparison.json) and [compiler provenance](evidence/provenance.json)
are retained here.

| Pass | Mean | p99 | Maximum |
| --- | ---: | ---: | ---: |
| First bloom downsample | 0.000000018 | 0 | 0.0000305 |
| Later bloom downsample | 0 | 0 | 0 |
| Bloom upsample | 0 | 0 | 0 |
| Additive bloom upsample | 0.0000991 | 0.001953 | 0.0078125 |
| Film composite with DoF/lens | 0.0000443 | 0.0004883 | 0.03125 |
| Film composite without DoF/lens | 0.0000103 | 0.0004883 | 0.002441 |
| AOV composite | 0 | 0 | 0 |

The first downsample's single unequal RGB component, additive blend's 603, and
full film composite's 243 are included in these statistics. The observed
full-film maximum is a real difference in this fixture, not an exact-parity
claim. Both GPUs changed pixels when switching the first-downsample path,
additive blending, DoF/lens flags and AOV mode. The comparison thresholds are
fixture-specific regression bounds, not perceptual acceptance criteria.

On the M6, the five checked-in prototype `generated/*.metal` stages and these
freshly converted current-source stages produced byte-identical output for all
seven cases. This is evidence for reusing the existing shader family on these
inputs, not proof that the experimental full-film graph binds every texture,
mip, grade, camera parameter, audio cue or lens flag exactly as Windows does.
The complete six-mip chain, live scene images, full-film playback, other act
grades, output/display color management and frame time are not established by
this fixture. No sustained 60 fps or release-quality claim follows from it.
