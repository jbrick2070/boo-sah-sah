# M6 source-effects results

**High source path tracing missed the 16.67 ms GPU budget on every frame where it actually ran.** Each resolution had 192 such frames, spanning eight shots. Every one returned the original four-path GPU marker and completed the spatial resolve. At 1440p those eight groups had GPU p95 values between 97.6 and 201.9 ms. At 1080p the range was 55.5–130.5 ms. The background-only groups at 32 s and 298 s did not use the source-ray path and are separated below.

The practical-light configuration kept the lit raster fallback. All 240 submitted frames at each resolution fit the GPU budget. Including live director update, CPU encoding and wait for GPU completion, 234/240 fit at 1440p and 239/240 at 1080p. At 105 s its 1440p serial p95 was 19.55 ms. This is a serial offscreen sample, with no display presentation or acoustic clock. It does not establish 60 fps throughout playback, and practical raster does not satisfy the full high-path requirement.

## GPU milliseconds by shot

Each cell is the p95 of 24 moving frames. Practical mode requests the source light tables, which the ray shader cannot bind. Path mode preserves high diffuse samples, rays, shader evidence, SIREN and spatial resolve wherever the source route accepts them. Glass, city geometry, lights and effects can additionally be cue-specific.

| Film time | Route | 1440p path | 1080p path | 1440p practical | 1080p practical |
|---:|---|---:|---:|---:|---:|
| 32 s | Taipei intro background; source path inactive | 11.01 | 7.12 | 11.36 | 7.29 |
| 86 s | Shanghai police glass | 97.63 | 55.50 | 8.90 | 5.43 |
| 105 s | Orchid and reflecting pool | 154.76 | 98.36 | 13.35 | 8.77 |
| 148 s | Orchid / city | 173.50 | 108.63 | 13.64 | 8.88 |
| 154 s | Madame N / orchid | 201.90 | 130.53 | 13.96 | 9.77 |
| 175 s | Sanctuary | 191.12 | 112.68 | 11.71 | 7.87 |
| 196 s | Particle mutiny | 154.65 | 98.96 | 10.85 | 8.25 |
| 250 s | Shenzhen / concrete canopy | 147.15 | 89.42 | 12.41 | 8.08 |
| 298 s | Orbital background; source path inactive | 2.86 | 1.68 | 2.83 | 1.70 |
| 350 s | Dawn / mirror and window | 158.26 | 98.36 | 8.10 | 6.20 |

## What appeared on screen

The [1440p contact sheet](evidence/contact-1440.webp) and [1080p contact sheet](evidence/contact-1080.webp) compare the two Mac configurations to available Windows raster stills. The helicopter skyline at 86 s, orchid silhouette and structures at 105/148 s, and waterfront composition at 250 s remain recognizable across all three columns. At 154 s, high-path output shows conspicuous mottled and rectangular patches on the pale ribs and lower wall. The practical raster and retained Windows raster are much smoother there. At 350 s, high-path output produces a dark reflected interior and strong directional plant shadows in the bathroom; practical raster shows a much flatter dark mirror. These are material visual differences. There is no matching Windows high-path capture, so the intended magnitude and cause are unverified. No denoising or sampling adjustment was made to improve the timing result.

Inspect native 1440p examples at [105 s with high path](evidence/1440-path-105-native.webp), [105 s with practical lights](evidence/1440-practical-105-native.webp), [250 s with high path](evidence/1440-path-250-native.webp) and [250 s with practical lights](evidence/1440-practical-250-native.webp). The sheets are scaled for inspection. The [capture hashes](evidence/images.csv) identify the full BGRA readbacks before compression.

## Interpreting the gap

At the slowest shot, 154 s at 1440p, the high-path median was 190.57 ms of GPU time and 2.28 ms of director update plus CPU encoding. The corresponding 1080p run had a GPU p95 of 130.53 ms. This points to resolution-dependent GPU work. The difference between configurations also includes practical lighting and the spatial resolve, so group timings cannot assign a precise cost to ray traversal, RMW traffic, TLAS construction, individual material evaluations or denoising.

The source [mesh shader](../../assets/shaders/m2_mesh.hlsl) traces material-dependent specular, sun/caustic and diffuse rays, including multi-path work; the Mac graph currently runs the raster opaque material pass before its depth-equal ray replacement and carries separate split guide targets. These are candidates for pass-level timestamp measurement. Any optimization must retain the rays, material selections, resolution and output. Candidate experiments include a source-identical depth/coverage prepass only for ray-replaced surfaces, faster exact ray traversal, and a TLAS refit for compatible instance layouts that preserves current-frame masks, transforms and lifetime. Require measured stage costs and matched GPU readbacks including fallback, alpha-tested occluders, visible glass and city highlights before replacing existing behavior.

## Evidence scope

The [group table](evidence/groups.csv) gives GPU, CPU and serial percentiles, cold seek wall time, budget counts and feature selections. [Per-frame timings](evidence/frames.csv) link to [deduplicated pass states](evidence/states.json), including rendered particle count, actual opaque/glass/city/motion consumption, director inference and ray/resolve receipts. The model sometimes used the scripted fallback; requested neural inference is not proof of ANE execution. The Taipei intro uses its own background tensor; its source-overlay tensor flag is inactive. The orbital route skips the source opaque encoder. The measured revision left the preceding shot's opaque status string in place on orbital frames. The report marks that route inactive and keeps the uncorrected text under `reportedOpaque`. No frame timing was removed or adjusted for this issue.

Renderer revision, test source and shader/model hashes are in [provenance](evidence/provenance.json). The other project GPU users explicitly released their slots before measurement. Normal macOS background activity was not controlled. See the [method](README.md) for warmup, sample choice, capture conversion and known missing coverage.
