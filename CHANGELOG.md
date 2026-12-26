# Changelog — BOO SAH SAH: The Glass Orchid Protocol

All notable milestones implemented in accordance with `docs/SPEC_v4.md`.

## 2.7.0.0 (Windows) / 2.7.0 (macOS) — The city's light in the orchid

### Picture

- **The city's light passes into the orchid** (5:34 to 5:45). Windows go dark one after another, the light runs down the petals' veins into the heart, and the flower carries it into the bathroom.
- **Glass petals bend the view at their edges**, and the keepsake's vase is a round lens instead of a flat green block.
- **The bathroom without ray tracing** has window sunlight, object shadows, contact lines and a mirror that shows the room.
- **Steam on the bathroom mirror** clears in uneven patches instead of regular waves.
- `--no-keepsake-light` turns all of this off on Windows. The Mac has no such switch. Benchmarks run without it, so scores stay comparable.

### Fixed

- The webcam switches off when a menu, file picker or dialog opens, and stays off afterwards. File pickers and dialogs wait until a frame without the camera picture is on screen.
- In a hardware Solo, seeking, stepping, looping and Restart stay inside the Solo's own range.
- The CUDA and Tensor comparisons change only the producer. The lighting used to differ between the two sides as well.
- The orbital shot no longer computes the caustic field or drives the bird workload, because it shows neither.
- macOS: film time no longer passes through `Float`. Each 60 fps frame's picture, captions and clean output now come from one audio sample. A paused or sought frame has no motion blur left over from the last move. Band timing of your own songs no longer drifts.
- macOS: a scene that was scaled down while something else loaded the GPU can return to full resolution at a later cut.
- Windows: motion blur compiles during start-up instead of in the first moving frame.
- Windows: the shaders for leaves compile only the two materials they draw. The ray-traced one is a quarter of its old size, and the shader databases shrink with it.
- Windows: scenes without the new light are drawn by a shader without its code, so Lite runs as fast there as 2.6.0.
- A camera preset (F2 to F7) or key 1, 2, 3, 5 or 6 leaves a Solo completely. A preset used to keep the Solo's range, so in the Codec Solo F2 showed 4:13.5 instead of 5:43.5. Keys 2, 3, 5 and 6 kept engines switched off that a dashboard Solo had switched off. Key 4 opens the NPU comparison and goes back to the Solo.
- A Solo that has ended stays ended after the NPU comparison, and its last frame never moves the picture back.
- The built-in score lines up with the picture again whenever play resumes, also after Explore. Songs play on as before.
- Closing the window switches the webcam off at once. A `W` that is lost to a drag or to another window still stops it. Each dialog opens once, in the order it was asked for, also after a graphics failure.
- A start-up worker that Windows refuses to create no longer sends the film to its fallback picture.
- Your own video gets 30 seconds to open instead of 3.5, so one on a sleeping disk, in a network folder or on a busy PC is no longer dropped. The film plays on meanwhile, and a video that opens late does not replace what you have chosen since.
- The live encoder view (`V`) no longer flickers to its substitute when a single picture comes late.
- A file dropped on the window takes its turn among the keys pressed before and after it.
- In Explore without ray tracing, the bathroom counter and the things on it cast their shadows also when the sun is below the horizon.
- Closing no longer crashes, in rare cases, when Windows stalls for over a second while NVIDIA's Streamline shuts down.
- `--start-seconds` stays inside the Solo it starts. A cue sheet longer than a day is refused with a message.
- macOS: Next Act no longer skips an act when pressed just before a boundary, and `.` on the finished film no longer steps back. Playback that something else stops just before the end waits there instead of ending the film. Pausing, Reduce Motion, Reduce Flashing and a change of edition leave no streak.
- macOS: your own songs drive the picture for up to an hour (six minutes before), a file you replaced is measured again, and a damaged song drives it as far as it can be read.
- macOS: command lines with a time outside the film or an unknown word are refused with a message.

### Release tooling

- `tools/shader_inventory.py` reads the list of shaders from the source. Both Store package checks use it. Their hand-written lists had missed 15 and 23 shaders the player loads. The names those lists did hold stay pinned, so the checks cannot lose one.
- Both Store package checks also refuse a compiled shader that the player does not load. For the three optional Shader Model 6.10 shaders, the packed player itself decides.
- The stress test first lets the graphics driver compile and store every shader. Its first run after a build used to fail on that.
- A test program that runs no test now fails, and `--require-debug-layer` holds for every test that asks for the debug layer.

## 2.6.0.0 (Windows) / 2.6.0 (macOS) — Motion, water and a living city floor

- **Motion blur.** Fast camera moves and wings streak like film, with a 1/60 s shutter at any frame rate. What the camera follows stays sharp, and so do text, captions, cuts and paused pictures. Reduced Motion and Reduced Flash turn it off.
- **Light in the sanctuary pool.** Caustic threads move with the ripples, the light fades towards the stone, and the hard seam across the water is gone.
- **Taipei's open ground** is a low city of lanes, gardens, car parks, tin roofs and lamps instead of one dark plane.
- `--no-motion-blur`, `--no-pool-light` and `--no-ground-life` turn each off on Windows. The Lite preset and every benchmark run without them, so scores stay comparable.
- **The lit fronts of the Pudong pavilions no longer flicker.** They lay exactly in the wall behind them.
- The macOS player has all three. At 1440p on an M6 Mac mini they add 0.7 to 1.8 ms a frame.

### Camera flights that keep a secret

- **Six flights rewritten for suspense.** Each one hides something and then shows it: a night heron seen only in a mirror (0:48), the flower out of frame while the caption asks "friend or trouble?" (1:40), a ring of light that closes round you (3:27), home over a dark wall (4:35), a gold light inside Taipei 101 (5:01), and a flower that turns out to stand in a bathroom vase (5:38.5). Film length, story order and captions are unchanged.
- **On the music.** The flights' key moments land on the bars and beats of the two songs the film plays. See `docs/film_shot_list.md`.
- **One move from the tower to the flower.** The city keeps its lights and haze until the scene really changes at 5:38.5, where it used to dim at the old 5:31 cut.
- **The bathroom arrives in one frame.** The terrace no longer slides away while the vanity comes up. Reduced Motion gets the same clean cut and otherwise keeps its gentle cameras. Walking in Explore uses the bathroom's pace from the same moment.
- **The heron crosses the mirror on every graphics card.** Its reflection used to need ray tracing. Without it, on a Mac or an older card, the glass stayed empty.
- During the first flight (0:48 to 1:22) Madame N, the stage director, no longer shifts the camera, as was already so from 1:30.
- The macOS player flies the same paths.

### macOS

- **The Mac film starts about three times sooner.** On an M6 Mac mini the first frame of a live launch takes about 1.0 s on the first start (3.0 s before) and 0.34 s on later starts (0.69 s before). The Metal shaders now compile side by side while the files load, each mesh is read once instead of twice, and shaders the film never draws with are left until something asks for them. Every file is still checked against its SHA-256 before it is used, and the picture is byte-identical.
- **Memory**: the app settles 30 to 95 MB smaller.
- **Ray tracing in the parity preview** is ready 26 s after it is first switched on, instead of 37 s.
- `--profile`, `--profile-film` and timed runs list the start-up stages, and `--profile` also reports CPU time. `--profile-rays` measures with ray tracing.
- **Parity preview**: held High frames and the spatial resolve work again. They had refused the shader since 2.5.0 because its reviewed version was not renewed.

## 2.5.1.0 — Fast starts again

- **Every start after the first shows the film in about 6 s instead of 34** (RTX 5080 Laptop GPU). Since 2.4.2 the app created a short-lived Direct3D device before telling Direct3D which app it is, and the shader cache was then never reused: every launch compiled the two ray-traced city shaders again, about 25 s. The app now says who it is first. The first start after an app or driver update still takes about 34 s.
- A unit test (`AppIdentityPrecedesEveryDevice`) keeps that order, and the results dialog test waits for its Save buttons instead of checking them in the instant they change.

## 2.5.0.0 — Cinematic camera flights

- **One unbroken take** from 1:30 to 3:27. The camera flies through the orchid's glass between acts, up the woven canopy, over the crown of the arch and out to meet the courier. Each set changes while the flower's lip fills the frame.
- **Three more flights**: on the wing with the black kites into the afterglow (3:46), home over the gardens against the last light (4:35), and a full turn around Taipei 101 with the airliner passing above the spire (5:01), then down to the terrace. The first two bank into their turns. Reduced Motion keeps the earlier, gentler camera, and Reduced Flash keeps the earlier kite shot.
- **Picture**: film grain no longer prints a diagonal hatch, the orchid turns to enamel without zebra stripes, stage lights fade instead of switching, tree crowns are round, street puddles no longer slide as the city moves at dawn, and bumps on procedural surfaces are lit from the right side.
- **Playback**: the display stays awake while the film plays, on Windows and macOS, and can sleep again when it is paused or finished (on Windows, also when it is minimized). F10 drops marbles as documented instead of opening the window menu, and keys pressed while the film loads no longer act on its first frame.
- **Settings**: a misspelled switch or name in a configuration file is reported, and the settings around it still apply. A file named with `--config` that is missing or has an error ends with exit code 2.
- **Fixes**: Spout receivers are released if a resize fails, DLSS no longer holds on to old render targets after a preset change, and the video encoder benchmark times only the measured frames.
- **Setup**: refuses to install over a folder that belongs to something else, removes kept settings when uninstalling, and takes back a folder that holds only settings from an earlier version.
- **Project**: unit tests check every flight for speed, smoothness and clearance against the shipped geometry, the software-rendered benchmark check in CI now really runs, and unused build options and settings are gone. See `docs/graphics_review_2026-12-21.md` and `docs/infinite_worlds_plan.md`.

## 2.4.3.0 (Windows) / 2.4.4 (macOS) — City surface relief and playback hardening

- **City surfaces**: parallax relief on city stone and asphalt from a new height map, and less repetitive ground (Showcase and up; `--no-surface-relief` turns both off).
- **Settings and diagnostics**: a failed configuration load discards partial settings (including camera opt-in), malformed numeric options are rejected, JSON keeps numeric precision, and benchmark and diagnostics exports report write failures.
- **GPU stability**: failed synchronous submissions are retired before temporary buffers are released, startup checks initialization and warm-up failures, and slow software renders no longer hit a flaky wait timeout or unsafe teardown.
- **Windows optional paths**: hardened Reflex, media, rendering and benchmark paths, with shared shaders verified.
- **macOS player**: the Metal film player joined the main branch, covering the whole six-minute film with transport, editions, translated captions and the soundtrack.
- **macOS technology dashboard**: a single-page HUD with Metal ray queries, opt-in temporal MetalFX, opt-in Madame N model and H.264 round trip, and clean RGB10A2 frame export.
- **macOS**: loads BC4 height textures and binds them in the raster and ray passes (the standard player keeps its previous surface-relief setting); the packaging script validates version and provisioning inputs before replacing staging files.
- **Release checks**: integration tests use the retail Agility SDK exports, Store payload checks are stricter, and `boo_compress_msix` gives lossless maximum MSIX compression. Results and remaining hardware caveats are in `docs/QA_2.4.3.md`.

## 2.4.2.0 — Living-City Craft & Story Pack, Benchmark Protocol 4, and 40-family DELETE PSDBs

- **Zero-regression `rasterOnly` tail-append architecture & Taipei basin horizon belt (Phase 1)**: added a `rasterOnly` tail-append pipeline in `TrilogyMeshRenderer` that preserves every pre-existing RT BLAS `VertexCount`, instance ID, and draw-batch order while leaving `assets/shaders/m2_mesh.hlsl` **100% untouched** (all six `m2_mesh*.cso` blobs bit-identical SHA-256 to `2.4.1.0`), plus a 14-sector / 544-block / 6,752-triangle frustum-culled Taipei basin mid-distance horizon silhouette belt (`kHorizonSilhouette = 141`, `--no-horizon-belt`) extending the Act 5 crown-orbit skyline toward the surrounding foothills (`Lite` trims outer tier).
- **Story-synced conformal procedural media facades (Phase 2)**: added 7 planar hero-tower conformal media facade bands (`kMediaFacadeBand = 142`, `--no-media-facades`) across Shanghai, Shenzhen, and Taipei rendered via a dedicated SM 6.0 pixel shader (`assets/shaders/m2_facade_ps.hlsl` -> `m2_facade_ps.cso`, 2 new precompiled PSOs in both opaque and RR passes) driven by narrative act state (`Calm Contour` in Shanghai, `Signal Hijack` in Shenzhen, and `Orchid Resonance` in Taipei with smooth 308–312 s crown-orbit reveal; bypassed on `Lite`, AOV debug, lamps off (`J`), and benchmarks).
- **River craft, IALA channel buoys & gap-only waterfront traffic (Phase 3)**: added a Huangpu river cruiser with animated wake (`kHuangpuVessel = 143`, `kVesselWake = 144`), a Shenzhen Bay patrol cutter (`kShenzhenPatrol = 145`) with 4 Region-A port/starboard channel buoys (`--no-river-craft`), and 22 gap-only Shenzhen East Bridge / Seawall Boulevard vehicle capsules (`kTrafficCapsule = 147`, `--no-far-traffic`; halved to 11 on `Lite`) with canonical wrap-reset motion vectors.
- **Layered airspace corridors & synchronized rooftop aviation warning beacons (Phase 4)**:
  - **Layered airspace corridors (`#5`, `--no-airspace-corridors`)**: added high-altitude Shanghai PVG/SHA and Taipei Songshan jets reusing the existing `kSkyPlane` BLAS (`0` extra BLAS bytes) plus two distant autonomous Shenzhen eVTOL commuter pods (`kAirspacePod = 148`, `rasterOnly`, submesh-grouped 4 instanced draw calls; 1 pod on `Lite`).
  - **Synchronized warm-amber rooftop warning beacons (`#7`, `--no-rooftop-strobes`)**: anchored 17 deterministic beacons (`5` Shanghai, `6` Shenzhen, `6` Taipei; `kRooftopStrobe = 146`, `rasterOnly`) on verified flat tower roofs with smooth `0.5 Hz` crown pulse (`0.65×–1.22×`), steady `0.65×` under `--reduced-flash`, and steady `0.85×` under `--reduced-motion`.
  - **Disciplined scope governance**: `#6` (Living Windows Cadence) was cleanly cut per the sprint plan's `+15 µs` Intel Iris Xe shader kill switch so `m2_mesh.hlsl` stayed untouched and integrated-GPU parity held across every phase. All 6 rollback flags (`--no-horizon-belt`, `--no-media-facades`, `--no-river-craft`, `--no-far-traffic`, `--no-airspace-corridors`, `--no-rooftop-strobes`) restore `0/18` pixel-identical output and `0` allocation deltas vs `2.4.1.0`.
- **4-GPU + dual-host WARP & Debug Layer verification**:
  - **RTX 5080 Laptop (`10DE:2C59`):** `18/18` RT and `18/18` Raster captures PASS (`0/10` px on all protected + Trilogy shots, `18/18` deterministic seek repeats, `0` extra BLAS bytes in Phase 4); `24/24` `--graphics-features --require-ngx` PASS; `70/79` read-only (`+R`) `boo_sah_sah.psdb` startup hits (`33.92 s` vs `43.07 s` `--no-shader-cache`, `-9.15 s` cold start, `0` `-wal`/`-shm` sidecars, `DXR: ACTIVE`, `FroxelFog` active); `21/21` `boo_integration_tests --require-debug-layer` PASS (including Spout2 & quarantined GPU lifecycle, with `testM1HeadlessDeterminismAndDxrVerification` aligned to compare Balanced vs Balanced bloom chains) and `0` D3D12 Debug Layer errors on production and `--inject-mesh-fail` fallback paths.
  - **RTX 4060 Laptop (`10DE:28A0`):** `64/71` read-only (`+R`) `NVIDIA_ADA_AD107.psdb` startup hits (`30.80 s` cold, `0` `-wal`/`-shm` sidecars, `DXR: ACTIVE`); interleaved vs `2.4.1.0` `-1.5%` raster (`1.4664` vs `1.4888 ms`), `+0.27%` path tracing (`7.7445` vs `7.7240 ms`), `-1.25%` DLSS (`1.9476` vs `1.9722 ms`); `0` faults across 5 live fullscreen sweeps.
  - **Intel Arc Integrated (`8086:7D67`):** `0.9788×` median (`12.8307` vs `13.1083 ms`, `-2.12%` faster) across 3× interleaved warm `integrated` runs vs `2.4.1.0`; `15/15` `--city-baseline --low-power-gpu` PASS.
  - **Intel Iris Xe (`8086:A7A0`):** `0.9995×` median (`13.3655` vs `13.3728 ms`, `-0.05%` faster) across 3× interleaved warm `integrated` runs vs `2.4.1.0`; `15/15` `--city-baseline --low-power-gpu` PASS; `2,134`-frame `0`-fault 30 s soak (`p50=13.91 ms`, `p95=18.88 ms`).
  - **CPU / WARP (`--force-warp`):** `971`-frame `0`-fault 30 s soak on Core Ultra 9 275HX (`p50=7.619 ms`) and `1,907`-frame `0`-fault 30 s soak on Core i9-13900H (`p50=11.99 ms`), `--verify-film-benchmark warp` PASS on both hosts (`protocol=4`).
- **Benchmark Protocol 4 & refreshed RTX 5080 references (Phase 5)**: incremented `kBenchmarkProtocol` from `3` to `4` (`RC4`, `PT4`, `DLSS-Q4`, Render test, Film tour) while keeping immutable Protocol 1–3 history intact; recorded mains-powered RTX 5080 Laptop GPU (`32.0.16.2147`) Protocol-4 720p references (`RC4` `0.7552 ms`, `PT4` `6.8709 ms`, `DLSS-Q4` `1.3811 ms`, Render test `32.5 s` / `1.5 Msamples/s`, Film tour `0.7 ms`) plus the 1440p CLI regression reference table in `docs/BENCHMARK_REFERENCE.md`.
- **Fresh `2.4.2.0` precompiled shader caches & strict Store MSIX**: rebuilt all 40 read-only SQLite `DELETE`-mode `.psdb` caches (`shader_cache\*.psdb`, zero `-wal`/`-shm` sidecars) stamped to `2.4.2.0` across NVIDIA (21 families, `69/77` unique compiled pipelines), AMD (16 families, `77/77`), and Intel (3 families, `77/77`) with retail DirectX 12 Agility SDK `1.621.0`, `m2_facade_ps.cso`, and all 3 retail SM 6.10 `LinAlg Matrix` neural `.cso` shaders (`507.23 MB` / `483.7 MiB` MSIX, `+0.85 MB` over `2.4.1.0` from `+764 KB` across 40 `.psdb` caches + `+48 KB` exe + `+13 KB` `m2_facade_ps.cso`, strictly under the `507.50 MB` ceiling).

## 2.4.1.0 — Visual craft pack, froxel cloud shadows, startup fog prewarming, quiet quality stabilization, and Benchmark Protocol 3

- **Defocused CA fade & Shenzhen skyline staging (Phase 1)**: added tap-aware defocused chromatic-aberration fade on Shanghai/Shenzhen exterior frames (`--no-ca-defocus-fix`) and restrained C1-feathered Shenzhen waterfront skyline staging visible in both primary and reflected views (`--no-skyline-stage`).
- **Froxel cloud shadows, practical range fade & startup fog PSO prewarming (Phase 2)**: extracted shared `cloud_common.hlsli` (0-byte DXIL diff), injected cloud shadows into `froxel_fog_inject_cs` alongside 70–88 m practical-light distance fade, and moved `FroxelFogPass` PSO compilation into startup `PipelineCompiler` so the 3 non-RayQuery fog PSOs hit straight from the bundled explicit `.psdb` caches (`68 / 77` startup calls on RTX 5080, `-8.74 s` cold start vs live compilation) with zero first-frame hitch. During Phase 2b isolation, Ada (`10DE:28A0`, RTX 4060 Laptop) failed both the Balanced Shenzhen `p95 <= analytic p95` and Act-2 repeat-seek equality admission gates and therefore was not admitted by default (analytic fog default; `--force-froxel-fog` opt-in retained).
- **Pane-masked glass rivulets, porous sill wicking, anisotropic brushed metals & quiet quality stabilization (Phase 3)**: masked exterior rain rivulets cleanly to window panes, added primary-only porous sill/apron wicking (`--no-wetness-v2`), added primary-only anisotropic GGX highlights on brushed steel/nickel (`part 173`, `mat 11`, `--no-aniso-metals`), replaced the disruptive center-screen "Lowered detail" overlay with a subtle side-rail status indicator (plus `--lock-quality` on discrete GPUs), and added 1440p CLI benchmark modes (`raster-1440p`, `path-1440p`, `dlss-1440p`, `dlss-rr-1440p`).
- **Gated craft pack & Xe/RTX register-pressure tuning (Phase 4)**:
  - **Conductor multi-scattering GGX (`#7`, `--no-ms-ggx`)**: added a `64 × 64 RG16_UNORM` Heitz (2018) VNDF LUT (`assets/textures/ms_ggx_lut.btex`, `16,448 B`) gated smoothly on metallic conductors (`smoothstep(0.05, 0.35, metallic)`) and wired consistently across direct, practical, primary IBL, RR guide/split-denoise demodulation, and RT secondary `traceSceneEx` hits.
  - **Box-projected local HDR reflection probes (`#9`, `--no-local-probes`)**: baked two `64 × 64 R11G11B10_FLOAT` 7-mip cubemaps (`assets/textures/local_probes.btex`, `262,192 B` raw / `103 KB` compressed; chosen over `128² BC6H_UF16` to eliminate offline BC6H encoding overhead within the same `262 KB` budget) for Shanghai riverfront and Shenzhen waterfront raster reflections, inserted before raster weather-sky blending with smooth apron/boundary fades.
  - **Deterministic resolve firefly clamp (`#11`, `--no-resolve-firefly-clamp`)**: added a zero-ULP delta-form 1-outlier-trimmed neighborhood clamp in `PSDeterministicResolve` (with NaN-safe protection carried in bit 15 of `modViewZ.x` and `rough0 < 0.065` mirror bypass) removing isolated non-RR path-traced fireflies with zero impact on RR, raster, or protected shots.
  - **Register-pressure refactor & multi-GPU verification**: narrowed `msBoost` to a scalar and kept `#9` clearcoat probe temporaries strictly scoped inside the probe branch, recovering Intel Xe SIMD16 occupancy and accelerating all four tested hardware GPUs over `2.4.0.0`:
    - **RTX 5080 Laptop (`10DE:2C59`):** Protocol-3 fixed-shot & Film tour benchmarks `-6.7%` to `-22.1%` faster (`Render test` `-0.5%`), `68/77` read-only PSDB hits (`30.99 s` cold), `0` D3D12 Debug Layer errors on production and fallback SRV paths.
    - **RTX 4060 Laptop (`10DE:28A0`):** `62/69` read-only `NVIDIA_ADA_AD107.psdb` hits (`31.51 s` cold, `DXR: ACTIVE`), `-3.2%` raster / `-1.1%` path tracing / `1.000×` DLSS interleaved vs `2.4.0.0`, `2%–13%` faster across all 24 showcase/balanced shots (`0` fog allocations), `0` faults across 4 live fullscreen runs.
    - **Intel Arc Integrated (`8086:7D67`):** `0.971×` median (`-2.9%` faster) across 3× interleaved `integrated` runs vs `2.4.0.0`; `15/15` `--city-baseline` PASS (`15/15` deterministic seeks).
    - **Intel Iris Xe (`8086:A7A0`):** `0.942×` median (`-5.8%` faster) across 3× interleaved warm `integrated` runs vs `2.4.0.0`; `15/15` `--city-baseline --force-froxel-fog` PASS (`0` fog allocations); `2,596`-frame `0`-fault 30 s Lite soak at `10.97 ms` p50 (faster than `2.4.0.0`'s `11.18 ms`).
    - **CPU / WARP (`--force-warp`):** `985`-frame `0`-fault 30 s soak on the Core Ultra 9 275HX host and `1,843`-frame `0`-fault 30 s soak on the Core i9-13900H host (`fallback_unsupported`), `--verify-film-benchmark warp` PASS, bit-exact audio synth `0xebdb23c54552ddd3`.
- **Benchmark Protocol 3 & refreshed RTX 5080 references (Phase 5)**: incremented `kBenchmarkProtocol` from `2` to `3` (`RC3`, `PT3`, `DLSS-Q3`, Render test, Film tour) while keeping immutable Protocol-1 and Protocol-2 history intact; recorded mains-powered RTX 5080 Laptop GPU (`32.0.16.2147`) Protocol-3 720p references (`RC3` `0.7304 ms`, `PT3` `5.4236 ms`, `DLSS-Q3` `1.0740 ms`, Render test `31.2 s` / `1.6 Msamples/s`, Film tour `0.7 ms`) plus the 1440p CLI regression reference table in `docs/BENCHMARK_REFERENCE.md`.
- **Fresh `2.4.1.0` precompiled shader caches & strict Store MSIX**: rebuilt all 40 read-only SQLite `DELETE`-mode `.psdb` caches (`shader_cache\*.psdb`, zero `-wal`/`-shm` sidecars) stamped to `2.4.1.0` across NVIDIA (21 families), AMD (16 families), and Intel (3 families) with retail DirectX 12 Agility SDK `1.621.0` and all 3 retail SM 6.10 `LinAlg Matrix` neural `.cso` shaders (`506.38 MB` / `482.9 MiB` MSIX, `+3.04 MB` over `2.4.0.0` fully accounted for by `+2.83 MB` across 40 `.psdb` caches + `+118 KB` compressed `#7`/`#9` textures + `+67 KB` DXIL + `+26 KB` exe/manifest).

## 2.4.0.0 — Stateless froxel fog, city practical lights, Wetness v2, OkLab tone mapping, and reliability hardening

- **Stateless `96 × 54 × 48` HG-Draine volumetric froxel fog (Phase 2B)**: added a 4-pass stateless froxel pipeline (`froxel_fog_inject_cs`, `froxel_fog_filter_cs`, `froxel_fog_integrate_cs`, `froxel_fog_composite_cs`) with Henyey-Greenstein–Draine scattering, practical-light injection, and smooth far-field analytic fog handoff. Enabled by default on the measured RTX 5080 Laptop GPU (`10DE:2C59`) at Balanced/Showcase/4K Ultra (other DXR 1.1 GPUs with ≥ 7,500 MiB VRAM default to analytic fog unless forced via `--force-froxel-fog`; automatic analytic fallback on orbital cutaways, Lite/Safe/non-DXR tiers, and constrained VRAM budgets; `--no-froxel-fog` opt-out). Live-verified on RTX 5080 Laptop (default on), RTX 4060 Laptop (default off; `2.1–4.5 ms` faster with `--force-froxel-fog` at `0.22–0.58 ms` fog p95), and Intel Iris Xe (clean analytic fallback, `0` fog allocations, `793.6 MB` peak VRAM).
- **City practical lights & tube spill (Phase 2A)**: added a tiled world-space cell grid (`t15`/`t16`) of street lamps and facade fixtures with Karis area/tube light spill across the city geometry and volumetric fog (`--no-practical-lights` override).
- **Wetness v2, specular anti-aliasing & exterior glass rivulets (Phase 3)**: added JCGT Eq. 13 geometric specular AA (`specularAA`), wet-surface clearcoat/roughness modulation, animated exterior glass rain rivulets, and unified multi-floor lit-window cluster coherence (`--no-wetness-v2` override).
- **6-level Karis bloom & asymptotic OkLab tone mapper (Phase 1)**: replaced legacy post-processing with a 6-level Karis-averaged bloom chain and a hue-preserving asymptotic OkLab tone mapper.
- **Benchmark Protocol 2 & refreshed RTX 5080 references**: incremented `kBenchmarkProtocol` from `1` to `2` (`RC2`, `PT2`, `DLSS-Q2`, Render test, Film tour) while keeping all historical Protocol-1 references intact; recorded fresh mains-powered RTX 5080 Laptop GPU (`32.0.16.2147`) Protocol-2 references (`RC2` `0.8135 ms`, `PT2` `6.9582 ms`, `DLSS-Q2` `1.1690 ms`, Render test `31.4 s` / `1.6 Msamples/s`, Film tour `0.8 ms`) and added an exact-value path-tracing workload guard (`checkPathTracingBenchmarkWorkload`).
- **Async media, audio, Spout2 & rendering resilience (Phase 0)**: separated async codec initialization with non-blocking probes and event-driven MFT waits; added generation-gated Media Foundation sessions with off-UI cancellation and a COM MTA process-lifetime reaper; made audio decode async and cancellable with coalesced handoff and per-track voice-ack reclamation; threaded committed `canvasGeneration` through neural/smoke descriptor caches; made Spout2 `completePublish` non-blocking tri-state; moved composite autofocus probes to `VSCompositeCanvas`; tightened raster glass refraction copies to the union of submitted glass bounds; optimized the audio synth (-24% CPU, bit-exact FNV-1a PCM verified); and added `scripts/verify_store_package.ps1` strict Store verification.
- **Fresh `2.4.0.0` precompiled shader caches**: rebuilt all 40 read-only SQLite `DELETE`-mode `.psdb` caches (`shader_cache\*.psdb`, zero `-wal`/`-shm` sidecars) stamped to `2.4.0.0` across NVIDIA (21 families), AMD (16 families), and Intel (3 families) with retail DirectX 12 Agility SDK `1.621.0` and all 3 retail SM 6.10 `LinAlg Matrix` neural `.cso` shaders within the raised `506,000,000 B` Store MSIX ceiling (`503.33 MB`, `+6.36 MB` over `2.3.1.0` from the 4 froxel PSOs and Phases 1–3 shaders across 40 families).

## 2.3.1.0 — Clearer resolution HUD, faster startup, and resilience polish

- **Fixed `Q` quality-preset banner labels**: corrected the shader's preset-ID mapping so `SAFE`, `BALANCED`, `SHOWCASE`, `4K ULTRA` (amber accent), and `LITE` all match the live preset exactly (`QualityPresetId`), and simplified the resolution readout to show the clean active output resolution (`WxH`).
- **Always-visible current resolution badge**: added a compact top-right resolution badge below the full-screen pill in full and compact HUD modes, with centered digits and automatic collision avoidance against the cue codec monitor inset, non-stacked benchmark card, narrow-window dashboard panel, and active `Q` preset banner (with cached-HUD invalidation so it never ghosts).
- **Fixed `hudFlags` bit 20 collision**: moved the CPU-director non-fallback flag to bit 25 so it no longer collides with the DLSS end-card credit flag on bit 20.
- **Faster startup asset verification**: replaced bit-at-a-time CRC32 over ~262 MiB of `.btex` textures and `.bmesh` geometry with portable slicing-by-8 IEEE 802.3 CRC32 (`include/boo/crc32.hpp`), cutting cold and warm load CPU time with identical checksums.
- **WASAPI audio auto-recovery**: replaced permanent give-up after 8 consecutive WASAPI reopen failures with a 5 s slow retry backoff (resetting immediately on Windows audio device notifications) so audio recovers cleanly after sleep/wake or unplug/replug.
- **Unicode drag-and-drop safety**: stopped converting dropped `std::filesystem::path` values to narrow ANSI strings when inspecting extensions or opening local media files, eliminating `std::system_error` crashes on non-ASCII/CJK filenames and paths.
- **Removed unused per-frame P95 sort**: eliminated an unused `QualityLadder::recentStats()` vector copy+sort executed on every frame in `main.cpp` and removed dead DLSS resolution HUD plumbing.
- **Release packaging guards**: `package_release.ps1` and `make-msix.ps1` now reject SQLite `*.psdb-shm`/`*.psdb-wal` sidecars before and after archiving, reject WAL-mode (`journal_mode=WAL`) `.psdb` files before staging (and inside the MSIX under `-RequireAgilitySdk`), and enforce at least 40 `.psdb` caches plus all 3 retail SM 6.10 neural `.cso` blobs whenever `-RequireAgilitySdk` is set.
- **Read-only Microsoft Store `.psdb` fix**: converted all 40 fresh `2.3.1.0` `.psdb` caches from SQLite WAL mode to `PRAGMA journal_mode=DELETE` so installed `WindowsApps` packages (Read+Execute ACL, no write permission) open bundled precompiled shader caches cleanly with zero `-shm`/`-wal` sidecars instead of falling back with `0x887A0033`.

## 2.3.0.0 — Retail SM 6.10 neural rendering, Benchmark fixes, and `Q` preset HUD

- **Promoted retail SM 6.10 `LinAlg Matrix` neural rendering**: wired retail DirectX 12 Agility SDK `1.621.0` + SHA-256-pinned retail DXC `1.10.2611` (`tools/fetch_dxc_retail.py`) so Tensor Core Cooperative Vector neural shaders (`neural_ntc_decode_tc_cs.cso`, `neural_nrc_infer_tc_cs.cso`, `neural_composite_tc_cs.cso`) build and ship cleanly in Store releases on supported GPUs, with automatic SM 6.0 fallback elsewhere.
- **Fixed Benchmark chooser 5-radio selection & dark theme**: corrected the `WS_GROUP` boundary in `results_dialog_layout.rcinc` so all five benchmark options (including **Film tour**) behave as one mutually exclusive radio group with full dark-mode styling and click forwarding.
- **Closed Explore ambience audio leak**: muted Explore ambience while the Benchmark modal is open and restored state cleanly on close.
- **Added dedicated `Q` preset/resolution banner**: cycling quality with `Q` displays a timed 3.5 s hold + 0.5 s fade banner showing the newly selected preset and resolution.

## 2.2.2.0 — Store certification stability update

- Hardened DirectX 12 precompiled shader cache (`shader_cache\*.psdb`) loading and legacy pipeline creation fallback on constrained GPUs and drivers, verified clean across Microsoft Store certification (`9P07MMBZ5H1H`).

## 2.2.1.0 — Smooth on low-memory PCs

- **Fixes a freeze on low-memory integrated graphics** (Microsoft Store certification 10.1.2.10, Lenovo ThinkBook 20WE): PCs with built-in graphics and 8 GB of RAM or less, or a small graphics memory budget, start in Lite; the app reads the Windows graphics memory budget and keeps its own use under 85% of it.
- **Lowers detail within seconds when frames run very slow** on integrated graphics (two frames over 0.4 s, or 2 s of slow frames) instead of after minutes, and resizes the picture at once instead of at the next scene.
- **The window keeps responding** while it waits on the GPU and while the picture is rebuilt.
- **A short on-screen notice** says when detail was lowered or when the app started in Lite for low graphics memory (25 languages).
- **Diagnostics**: an always-on log of the last three runs in LocalAppData\BOO SAH SAH\logs (graphics chip, RAM, memory budget, quality changes and their causes, and any main-loop stall with what it was waiting on), with no personal paths or names.
- **Precompiled DirectX 12 shader caches (explicit `.psdb` across NVIDIA, AMD, and Intel)**: bundles retail DirectX 12 Agility SDK `1.621.0` (`D3D12\D3D12Core.dll`) and 40 read-only `.psdb` shader caches in `shader_cache\` (NVIDIA Turing/Ampere/Ada/Blackwell, AMD RDNA 3/4, Intel Arc B-Series / Core Ultra Series 2–3), automatically selecting the active GPU's adapter family via `ID3D12Device16::CreateShaderCacheSession1` (`FILE` mode) + `ID3D12Device17::SetDefaultPrecompiledShaderCacheSession` with zero `d3dconfig`, registry, or Developer Mode overrides. Reports GPU, display driver, PSDB hits / startup pipelines, first-frame startup time, and DXR state in the Results window (`PSDB` row), startup log (`[ShaderCache]`), and `--export-diagnostics` JSON, with automatic live compilation fallback on any non-matching GPU or driver (and `--no-shader-cache` opt-out).
- **Xbox controller support (dynamic XInput across slots 1–4)**: full Film playback control (`A` Play/Pause/Replay, `B` Back/Exit layer + windowed Exit confirmation, `X` Captions, `Y` Explore, `View` Fullscreen, `LB`/`RB` Acts, `D-Pad` Seek/Volume), enhanced Interactive Explore flight (`L3` hold boost, `R3` FOV reset, `D-Pad` Hero Presets/Wipe/Clear Marbles, `B`/`Y` exit preserving pause), safe paused-film `Menu` hold-and-release (`900 ms`) trigger to open the **Run benchmark** chooser without risking accidental interruptions during playback, full controller navigation inside the Benchmark / Results dialog (with visible focus cues, scrollable dark-themed confirmation modals, and atomic non-overwriting quick saves under `Pictures\BOO SAH SAH\Results`), and Win32 sleep/wake (`WM_POWERBROADCAST`) pause/revalidation. Zero static `xinput*.lib` PE imports.
- Live-verified on RTX 5080 Laptop (`boo_sah_sah.psdb`, zero-config PSDB hits), RTX 4060 Laptop (`boo_sah_sah.NVIDIA_ADA_AD107.psdb`, zero-config PSDB hits + active DXR), Intel Iris Xe Graphics (native and low-memory budget cap), Intel integrated graphics, and WARP.

## 2.2.0.0 — Watch the benchmark

- **Render test**: one path-traced 1920 x 1080 frame of the orchid in the sanctuary builds up tile by tile from the centre (64 x 64 tiles, 24 samples per pixel), with a live counter. The score is render time and Msamples/s; the finished frame is shown in the results and **Save picture…** saves it at full resolution. GPUs without ray tracing run a supersampled raster version, scored separately. RTX 5080 reference: 23.3 s.
- **Film tour**: six scenes from the film (dusk opening, sanctuary, particle vortex, Shanghai river, orbit, dawn bathroom), each warmed up and measured on its own, joined by short crossfades. The score is the geometric mean of the scene medians, with every scene in Details. RTX 5080 reference: 0.55 ms.
- **A cleaner benchmark window** in a dark Windows 11 style: rounded corners and Mica, compact pages sized to their content, a description and rough length for each test, a real progress bar (it fills once from start to finish), standard-size buttons, Windows 11 radio choices and a dark Details table. The title now reads Benchmark.
- The existing Raster, Path tracing and DLSS Quality tests and their references are unchanged.
- New text in all 25 languages.

## 2.1.1.0 — A clearer benchmark window

- **The results window shows the answer first**: typical and worst GPU frame time next to the RTX 5080 reference, a one-line comparison, and what ran (mode, render and output size, whether DLSS ran on the GPU). The full table is behind **Details**.
- **Two save buttons**: **Save picture…** saves one PNG and **Save text…** saves one text file, each through the standard Save As dialog. The old "save picture and text" folder picker is gone.
- **A DLSS note** explains that DLSS adds a fixed cost per frame, so at the 1280 x 720 test size it can cost more than it saves.
- **Cold and warm start rows**: a launch counts as cold when the app or graphics driver changed since the last launch. Your latest cold and warm start times are remembered; the RTX 5080 reference is 36.7 s cold and 7.4 s warm. The reference column no longer says "Unavailable" for startup.
- New text in all 25 languages.

## 2.1.0.0 — A richer film, and smooth on integrated graphics

- **The city lights up window by window** at 23-32 s of the opening, directly and in the pool.
- **A photographic grade for each act**, switching on the cuts: warm dusk, a cool sanctuary, blue-green Shanghai, a harder signal intercept, a neutral orbit and a soft dawn. Evaluated once per frame.
- **A night heron seen only in the obsidian mirror** at the 0:59.5 hold, a real bird in the ray-traced reflection; facing stelae now reflect each other up to three times.
- **Authored focus pulls** (onto the reflected heron, along the canopy ribbons, through the dawn window to Taipei 101) with an oval anamorphic bokeh, using a depth-of-field distance that follows reflections and glass.
- **Egrets leave at dawn** past the bathroom window; close-up material details on the enamel, Madame N's iris, the parcel latch and the canopy ribbon; steam that clears from the dawn mirror.
- **Before/after wipes in the Hardware Solos**: LIVE DXR / SUB RAST, LIVE CUDA / SUB HLSL, LIVE NPU / SCRIPT LIGHT, rendered for real on both sides and shown only where the hardware runs the live path.
- **GPUs without ray tracing**: glass now shows the scene behind it instead of a stand-in.
- **GPUs without CUDA** now show the particle vortex around the orchid in the sanctuary act, following the CUDA formation, and the canopy ribbons glow on integrated graphics.
- **Lite mode** for Intel HD/UHD 500-600 graphics and WARP (960x540, lighter effects), an automatic step down from Safe, and a 640x360 safety rung. Heavy services no longer start before the preset is chosen, and Safe and Lite allocate much less GPU memory.
- **The on-screen dashboard is cached**: it cost 25 ms per frame on Intel Iris Xe; now about 0.3 ms. Lite on Iris Xe runs at 44-60 fps with the dashboard on.
- **Testing**: a cross-GPU capture comparison with a pixel tolerance (`tools/compare_captures.py`), integration captures on the integrated GPU (`--low-power-gpu`), and bounds checks on every CPU write into mapped GPU buffers.
- Known: the test-only `--force-warp --warp-full-path` mode still ends with a heap fault inside the first seconds; the shipping app does not use it.

## 2.0.0.0 — Measure your own PC

Version 2.0 ships the film benchmark below together with everything in 1.1.13.0, which was not published separately.

- The benchmark allows longer, still bounded, times for a first run and for slower graphics. Closing the app hides it and stops sound before the graphics are released.

- Choose **Run benchmark** in Hardware Orchestra or press **Ctrl+B**. The viewer pauses the film and offers raster, native High path tracing, and DLSS Quality. Each option explains its requirements on the selected adapter.
- The results table aligns measurements for the current run and a matching RTX 5080 Laptop GPU reference. It gives the median and longest GPU frame time for a six-second shot, the number of valid samples, and the rendering paths observed. An interrupted or substituted run shows its outcome without a timing score.
- The CPU and NPU rows identify the processors on each rig when available and show their role in the test. The CPU runs the scripted director, and the three fixed GPU protocols leave NPU inference off.
- Save the card as a PNG and a text file in a local folder. The report action opens a public GitHub form after confirmation. All 25 interface languages cover the selector and the card.

## 1.1.13.0 — Never frozen, and the city on every GPU

- Fixes the Store's two rejections. Version 1.1.10 appeared frozen at launch on an Intel UHD 620 laptop (10.1.2.10): it compiled two 1 MB dashboard shaders on the window's thread. On a cold start here its window did not answer for about five minutes.
- **The city now draws on GPUs without double-precision math** (Intel Iris Xe, Intel Arc cards, Snapdragon laptops by published reports). `m2_mesh.hlsl` chose between plain numbers (`c ? 0.5 : 1.0`), which DXC types as double; those GPUs cannot build such a pipeline, so every version up to 1.1.12 dropped to the emergency test picture there. 106 literals are now typed float; the film's frames are unchanged pixel for pixel. A unit test (`ShadersRunOnEveryGpu`) fails if any shader needs double or 64-bit integer math.
- All graphics start-up runs on a loader thread; the window's thread only paints and answers. The window opens before the hardware probe.
- The loading screen shows each step as it runs, with its file and time, and says on a first start why it is the longest (25 languages).
- Integrated graphics start light: the Safe preset, raster lighting, no ray tracing resources and no neural rendering suite. Cold first start on Intel Iris Xe: 6 s.
- The dashboard shader's first text pass stands outside its loop: about 190 ms to 5 ms a frame on Intel integrated graphics, pixel-identical over 3,320 dashboard states; NVIDIA unchanged.
- If the city still cannot be built, the built-in scene draws instead. If the emergency test picture appears, a message names the GPU and the reason and offers to open the report page.
- Closing during loading hides the window at once. A frame that waits too long for the display is paced on its fence instead of being dropped. `--low-power-gpu` runs on the integrated adapter for testing.
- Optional graphics abilities are checked before use. An adapter without Shader Model 6.0, or a graphics start that fails, ends with the unsupported-graphics message. The neural suite needs compute reads of 16-bit float and 8-bit images, and the ray-traced city needs wave operations; where the suite is not built, its controls stay off and the log says why.
- The unit tests find the built shaders when CTest runs them. The privacy policy names the files the app keeps; the app's own captures never include the camera.
- Closing during loading starts nothing more (no sound, camera or benchmark). A benchmark after a light start runs without ray tracing. NVIDIA's runtime starts only on NVIDIA graphics, on the loading thread. A ray-traced pipeline the driver cannot build now costs ray tracing, not the city. If no picture at all can be built, a message says so.
- Graphics recovery runs on its own thread, so the window keeps answering. The camera runs only while its LIVE CAMERA label can be shown. The listing says ray tracing needs a supported card. The camera also stops when the window is minimised or too small for its label; closing or failing during a recovery ends cleanly.
- AMD graphics start with raster lighting: on a Radeon Pro V710 the ray-traced city hung the card and the app exited. After any graphics reset the app now recovers without ray tracing.

## 1.1.12.0 — No wait on the first start

- The first start after an update no longer holds on the loading bar, and reaches the film in 27 s instead of 58 s on an RTX 5080 Laptop GPU (`--cold-shader-cache`). The two shaders that draw the HUD over the film took the driver 44 s each to compile (53 s alongside the rest): every text call (`sampleWord4/8`, the number and timecode helpers, the stroke font) was inlined at its call site, about 1,500 copies of the glyph code in 1.1 MB of DXIL. Now each text call is a *run*, and a pixel draws the HUD in passes: each pass draws with the coverage of the runs resolved so far and notes the first unresolved run whose box holds the pixel, and a single glyph evaluator rasterises it between passes. 97% of pixels need one pass, none needed more than six over 3,600 HUD states. The shaders are 191 KB and 199 KB (with frame-generation outputs) and compile cold in 1.5 s; DXC builds them in 2 s instead of 37.
- Frames without the overlay or in hudMode 3 use their own pipelines (`-DBOO_PRESENT_CLEAN`, 45 KB, 0.16 s to compile) that leave out the overlay-only layers, so their registers stay few.
- The neural rendering suite's eight pipelines compile side by side (2.3 s instead of 8 s one after another, with the bar frozen at 78%). The longest wait left on a cold start is the two ray-traced city pipelines, about 15 s, while the bar creeps on the memory gauge.
- The HUD takes about half the GPU time. The present pass at 3840x2160: full dashboard 1.10 to 0.56 ms, A/B 0.66 to 0.41 ms, compact 0.56 to 0.51 ms, studio dock 0.67 to 0.59 ms, overlay hidden 0.18 to 0.15 ms (with frame-generation outputs alike). In the app at the default settings, GPU frame time p50 10.0 to 9.6 ms.
- The HUD looks the same. Of the 102 stable golden captures, 92 are byte for byte identical; the 10 that show the HUD differ in 62 pixels, by one level of 255, on the edges of glyphs (the stroke maths is no longer constant-folded per call). Comparing old and new shaders directly over 3,600 HUD states (every hudMode, panel, A/B engine, codec view and inset, captions, end card, LIVE CAMERA, the full-screen pill, translated labels, frame-generation outputs) gives at most one 10-bit level on about 3 pixels in a million; the hudless scene output is identical.
- With far less shader work left to the driver, the process now leaves Task Manager about 6 s after closing a first start instead of 43 s.
- The app looks and sounds closed the moment you close it. After a start that compiled shaders (the first after an update), releasing the D3D12 device waits while the graphics driver finishes its own background shader work: 43 s after a cold start, under 0.1 s once the cache is warm. Until now the music played on and, when closed with Esc, the window sat frozen on screen through that wait. The sound now stops and the window leaves the screen and taskbar first; the driver then finishes out of sight, so its cache is still complete for the next start. `--log-level debug` logs each shutdown step's time.
- The film ends gently. The music fades out over its last 8 seconds and is silent as the picture ends, instead of stopping dead on the last frame (`AudioEngine::setEndFade`, set each frame from the time left; not when the film loops or in the free camera). Once it has ended, the transport bar's PLAY and NEXT become one PLAY AGAIN button, and the studio dock's NEXT SCN reads PLAY AGAIN; either restarts the film. The label is translated in all 25 languages (catalog key `hud.play_again`, the atlas's last free cell).

## 1.1.11.0 — A faster first start

- The first start after an update takes 58 s instead of 2½ minutes on an RTX 5080 Laptop GPU. After every app or driver update the graphics driver's shader cache is empty, and timing each stage showed where the time went: 44 s for each of the two shaders that draw the dashboard over the film (plain, and with frame-generation inputs), about 16 s for each of the two ray-traced city shaders, and under half a second for everything else. The CUDA, tensor and codec runtimes load in under 0.1 s. Those big pipelines now compile side by side on threads of their own while the rest of start-up carries on (`PipelineCompiler`).
- The loading bar has a fourth gauge, shader code compiled into pipelines (`Shaders 2.2 / 4.3 MB` under the bar), against what the last start compiled. While start-up waits for those compiles it keeps repainting the bar and answering the window, which can be moved or closed.
- The bar still holds for about 20 s near the end of a first start after an update, while the dashboard shaders finish. Later starts are unchanged: 7 s to the film, pipelines from the cache.
- `--cold-shader-cache` starts as after an update: the driver ignores its shader caches (needs Windows Developer Mode). `--log-level debug` logs how long each start-up stage and each of those pipelines took.

## 1.1.10.0 — Street life

- Taipei's mapped streets are lined with trees and lamps: about 1,200 street trees (broad crowns and taller narrow ones, every 10 m on the pavement) and 650 lamps whose luminaires glow at night. They are placed by walking every kerb of the surveyed roads, and an occupancy grid keeps them clear of junctions, walls, water and elevated roads.
- Groves of five to seven trees fill the open ground between the blocks round the terrace and Taipei 101: parks, scattered clumps and clearings, set by a slow noise field and thinning out at the edge.
- Planters line the Xinyi arcades below the terrace.
- The generated towers' roofs vary: a crown on some, and on the rest a plant deck (tank, condensers, a mast), a roof garden or a lit blade sign.
- Lit shopfronts and lobbies glow round the foot of every generated tower at night.
- Over the open city at night the moon stands lower, so the towers' faces take a raking light. The terrace keeps its high key.
- A tree or lamp is one instance: the shader tells bark from leaves and pole from lit head by height, in raster and in ray-traced reflections alike. Trees, lamps, groves and rooftop sets are not collision geometry, so bird routes and PhysX bodies are unchanged.
- Cost on an RTX 5080 Laptop GPU at 1440p (city baseline, 60-frame medians): 0.2 to 1.4 ms on Taipei shots, highest median 13.9 ms.

## 1.1.9.0 — A new sky

- The sky is computed from how sunlight scatters in the air: Rayleigh, Mie and ozone single scattering at 16 wavelengths plus multiple scattering, baked for ten sun elevations by `tools/gen_sky_table.py` into the city shader. The same sky lights everything outdoors, colours the haze and lights the clouds, whose sunward edges stay lit after the sunset below and redden as the light goes.
- Nights are no longer black. The sky holds the blue hour (the sun 6.5 degrees below the horizon where it set), with an afterglow on that bearing, so the skyline and its lit windows read clearly. The low air at night is dark and blue, and the sky's fill is eased, so far windows still show through the haze.
- "Last Light" keeps a truthful golden hour: a warm white balance while the sun is low, and a warmer glow round the sun, which the reflecting pool mirrors.
- Lit windows and signs glow softly (bloom from brightness 0.8 instead of 1.35, spread wider), and the final grade adds a gentle print saturation.
- `boo_integration_tests --film-captures --film-capture-seconds 4,18,30` captures chosen moments of the full film for a quick look.

## 1.1.8.0 — "Last Light"

- A new 45-second opening at dusk: the sunset in the reflecting pool, a silk banner streaming in the terrace wind (baked PhysX GPU cloth), a kettle of 32 black kites leaning with the same wind beside Taipei 101, the sun setting and the city's lights coming on, then the orchid. Written by Claude Fable, reviewed by Codex and Antigravity.
- The dashboard's PhysX row reads `BAKED CLOTH` while baked PhysX cloth is on screen with the dial off.
- The renderer's moving-mesh path now drives any number of baked cloth surfaces (the canopy refits its ray-tracing structures, the banner rebuilds its own each frame).

## 1.1.7.0 — Hardware sensors, the GPU workout, the bird flock and the PhysX suite

- The dashboard reads the GPU's own sensors: temperature, power against its limit, clock and load, with a warning while the card is power or thermally limited. On a PC with several GPUs it follows the one the app renders on. A CPU line shows system load and the app's share.
- A **Workout** dial adds ray-traced birds to load the GPU: 40 at level 1, 32,000 at level 9, and at level 10 as many as the machine can fly, up to 200,000. The film's own birds are unchanged.
- The workout never takes the frame rate under a floor of 24 frames per second. It releases birds in batches, checks the frame rate after each, aims for 28 to stay ahead of the floor, and lets birds go at once if the frame rate falls. `--workout-floor-fps` changes the floor or switches it off. The flock is posed on every CPU core, so the GPU stays the limit.
- Past 4,000 birds a flock grows as real ones do: more skeins in wider lanes, kettle after kettle in further thermals, a broader extended cluster.
- A **Full screen** button in the top-right corner. Full screen it reads **Exit full screen**, and `Esc` now leaves full screen instead of closing the app.
- A **PhysX** row (test-rig builds with the PhysX SDK): `Shift+P` dials through NVIDIA PhysX genres: smoke (NVIDIA Flow vapour rising through the kites' thermals), rigid (a shower of enamel marbles on the GPU rigid-body solver, landing on the real buildings), fluid (a small cloudburst on the GPU position-based fluid solver) and soft (two dozen soft microbes on the GPU finite-element soft-body solver, squashing onto the buildings). Each is an accent on one block of the city.
- Film physics baked offline with PhysX: the parcel case swings on its line, Madame N's iris opens as a geared mechanism, Taipei 101's tuned mass damper swings in the tower, and the canopy ribbons are GPU cloth billowing in the terrace wind.
- The renderer can now draw meshes whose vertices move (the cloth first): raster, ray tracing and the path tracer see the same surface, and DLSS gets per-vertex motion vectors.
- `--physx-route-test` checks every bird route against the buildings with a 5 m clearance; the workout flock's flight data was adjusted to pass, and two of the film's Taipei kites now fly a little further in from a building they passed within 1.7 m of.
- The Explore marbles roll on PhysX in test-rig builds, with continuous collision detection; the built-in solver remains for other builds.
- A real loading bar at start-up. It counts bytes: files read into memory, system memory and GPU memory as they fill, against what the last start on this machine reached. Every asset the manifest lists is checked against its SHA-256 as it loads.
- The extra birds fly real flight formations, named as ornithologists name them: an extended cluster behind the film's birds, great egrets (*Ardea alba*) in vee, echelon, column and front, or black kites (*Milvus migrans*) in a thermal-soaring kettle.
- A bird camera follows the flock in place of the film's shots.
- `--export-diagnostics` reports the sensors, CPU load and workout.

## 1.1.6.0 — Neural rendering, Tensor Cores and a collapsible dashboard

- A **Neural rendering** section in the upper-left dashboard runs three neural networks on the GPU every frame: neural shading, neural texture compression and a neural radiance cache that trains online. Each row shows its GPU time and quality in dB. Click a row to switch that network, click its badge to solo it, and press `Shift+N` to switch the whole suite. The suite is off by default.
- `--test-rig`, or `test_rig = true`, switches on every GPU feature at once. `--export-diagnostics` now reports the neural figures.
- Test-rig builds (`ENABLE_LINALG_PREVIEW`) run network inference on Tensor Cores through the Shader Model 6.10 preview. The dashboard shows `TC` or `SC`, and Shift-clicking the heading switches between them.
- The upper-left dashboard collapses. Press `` ` `` or use **[-]**, **[+]** and **[X]** to switch between the full table, a two-line mini strip, and a small **HUD +** tab.
- `tools/train_neural_weights.py` trains the offline networks into `assets/neural/neural_networks.bin`. The neural texture comes from the film's own Glass Orchid frame.

## 1.1.5.0 — Cinematic camera and real-time graphics (release candidate)

- Circle the Glass Orchid and Taipei 101 in two separately framed shots. A survey-based terrain mesh extends around the Taipei basin. The camera also follows the river patrol, a parcel delivery, the black kites and the aircraft over Shenzhen.
- Change path-traced lighting, DLSS upscaling, Ray Reconstruction, Frame Generation and Reflex from the upper-left dashboard. Full and Compact views show the selected mode and measured state in all 25 supported languages.
- View rendered and presented frame rates alongside the hardware workloads. The NPU displays its inference time and rate independently.

## 1.1.3.0 — The seven-scene film and hardware comparisons

- Taipei gains covered arcades, ceramic walk-ups and stepped office towers. Shenzhen’s waterfront surrounds the aircraft with more varied rooflines and lit floors. Repeated building parts share geometry in the normal view and in ray-traced reflections.
- Nearby windows show six authored room interiors as the camera moves. Distant blocks use grouped window lighting that stays readable across the skyline.
- The Hall of Mirrors has etched brass panels, and gold and jade threads run through the Neural Velvet canopy. The director steers two flower-shaped pools of light across Madame N’s stage. Particle Mutiny has two colored streams with tracers that follow their motion. Pearly enamel grows from the bases of the finale’s crystal petals before the dawn reveal.
- Click a hardware row to compare its effect during any act, including while paused. Switch engines using the tabs above the image, then close the comparison to return to the previous HUD. The NPU comparison shows the active director and scripted lighting on the same GPU-rendered shot. The **[4]** control still opens the sanctuary demonstration.
- The soundtrack now starts with the film clock after graphics warm-up. Slow startup keeps the opening music aligned with the first scene.

## [Unreleased] — Soundtrack and director comparison

- The bundled soundtrack uses lossless recordings from the four WAV masters. Playback applies the volume control directly. Music imported through the file picker or drag-and-drop keeps its original filename, including Unicode characters.
- Press **4** to compare the neural stage director with scripted lighting in the same sanctuary shot. The Hardware table identifies the active route and reports completed inferences, latency, and measured rate. Seeking uses scripted lighting until the model returns a result for the new scene.
- The codec row reads **Idle** between Signal Hijack scenes.

## 1.1.0.0 — Shenzhen aircraft and recursive effects

- The opening camera looks out across Taipei 101, arcaded shophouses and nine rows of city blocks extending toward the mountains. The Shenzhen waterfront gains an elevated railway, a five-car train, a twin-leg tower with skybridges, and outer neighborhoods around the bay.
- The camera follows the six-rotor aircraft through its approach over Shenzhen. The cockpit, wings, and tilt rotors have new geometry, and six iridescent wakes follow the aircraft down to the pad.
- Cinema mode keeps the selected rendering resolution during the intercept sequence. Telemetry carries the compressed broadcast in an inset. The full-screen codec and A/B controls remain available.
- Press **7** to change effects detail. Higher settings add finer recursive patterns to Neural Velvet, more particles, and detail behind city windows. Safe mode uses the lowest setting. The control is localized in all 25 display languages.

## [Unreleased] — Live Audio Reactivity

### Added
- **`AudioReactiveFollower`** (`include/boo/audio_reactive.hpp`, `src/audio/audio_reactive.cpp`): converts the audio engine's measured low / mid / high band RMS of the real mixed output (procedural score, bundled OST or imported track) into smoothed drive signals with per-band automatic gain, asymmetric attack / release, and low-band onset beat detection. Beat retriggers are capped below 3 Hz; `--reduced-flash` disables the beat and halves / slows the bands. Carried on `FrameContext::audioReactive`.
- **Skyline spectrum analyser**: each tower's lit windows listen to one band (bass, mids or treble, chosen by building hash), with the level climbing the facade like a VU meter.
- **Scene response** in `m2_mesh.hlsl`: jade accents shimmer with treble, the Neural Velvet ribbon swells with mids, micro-flora and the orchid's nectar glow pulse on the beat, light shafts and water chop / rain rings breathe with bass, and the orchid's thin-film colours shift with treble.
- **Lens response**: the beat gently pumps bloom, anamorphic streaks and chromatic fringing in the composite.
- Unit test `AudioReactiveFollowerBeatAndFlashSafety`.
- Integration test `AudioReactiveDriveReachesCanvasDeterministically`. It checks three things:
  - Band and beat drive both change the canvas.
  - A given drive renders identically every time.
  - A later zero-drive render is unaffected, so seek determinism holds.
- Rain-ripple band-limiting now scales with the real canvas height and field of view. It is unchanged at the 1440p reference, keeps resolvable ripple detail at 4K, and filters slightly harder at 720p.
- **24 languages besides English**, following the Windows display language (`--lang <tag>` overrides):
  - Captions, the end card, HUD labels, the camera indicator and window-title words come from string catalogs in `assets/strings`. They are drawn with Windows system fonts through DirectWrite into a text atlas (`include/boo/ui_text.hpp`, `src/render/ui_text.cpp`) that the present pass samples one texel per pixel. Arabic is shaped and laid out right to left. No font is bundled.
  - English keeps the shader glyph tables and is unchanged, apart from the fix below.
  - The Store package description (`packaging/msix/descriptions.json`), the Store listing text (`packaging/store-listing.md`), and the two Windows message texts (`src/app/localization.cpp`) are translated too.
  - Unit tests `UiTextLanguages` and `UiStringCatalogs` (complete catalogs, protected tokens kept, every caption line has an entry, every HUD label fits its box at every HUD size).

### Fixed
- The first row of the LIVE GPU table read `RT[X` (a key hint cut off by the four-character label). It now reads `RT`.
- The capture key (F12) silently saved nothing when the app was started from the Start menu or the Store package, where the working folder cannot be written (`create_directories: Access is denied`). It now falls back to `Pictures\BOO SAH SAH`.
- `packaging/msix/make-msix.ps1` failed on every run: it tried to create an `Assets` folder that the staged app already has.

### Notes
- The drive is packed as RGBA8 into the one spare scene DWORD (root signature size unchanged). It is zero in test / capture contexts, debug AOV modes and progressive accumulation, so deterministic seek captures are unaffected.

## [Unreleased] — RTX Showcase Additions (merged onto Film Quality & Robustness)

### Added
- **Ray-marched volumetric light shafts** in `m2_mesh.hlsl`: three march steps per pixel, each firing a sun/moon visibility ray (`traceShadow`, alpha-cutout aware) through a height-falling exterior haze with Henyey-Greenstein phase. They are added to both the composited and NRD-split (`nonIndirectColor`) outputs, use the existing temporal IGN scheme (stable under REBLUR / progressive accumulation), and are counted in the issued-ray telemetry. Indoor rooms stay clear, matching the aerial-fog rule.
- `PSSky` (RT) carries the shafts into open sky. The sky now draws **after** the Z-prepass and opaque passes at the far plane (`z = 1.0`, `LESS_EQUAL`), so it shades only uncovered pixels and its rays never trace under geometry.
- **Rain-impact ripples** (two decorrelated ring grids) on exterior puddles and open water, with distance fade before they can alias.
- **Thin-film iridescence** on exterior Glass Orchid petals and sepals (single-layer interference sampled at R/G/B wavelengths).
- **Cinematic lens composite** (`PSCompositeCanvas`, film mode only; AOV modes unchanged): autofocus thin-lens bokeh depth of field (24-tap golden-angle, foreground-aware gather from the M2 linear distance target), lateral chromatic aberration, four-octave anamorphic streaks, pseudo lens ghosts + chromatic halo (off under reduced flash), film halation and luminance-weighted grain. The shared graphics root signature's SRV table grows from 2 to 3 descriptors; the composite binds `[2]=sceneDistance, [3]=sceneHdr, [4]=bloomMip0`, and lens flags ride in bits 8–9 of the existing mode word.

### Notes
- All 34 shader rules in `CMakeLists.txt` compile cleanly with DXC 1.8 (`-Ges -WX -O3`, DXIL-validated). The C++ changes were not compiled (no MSVC / Windows SDK in the authoring environment); run `scripts/run_smoke.ps1` and re-measure frame times before release.

## [Unreleased] — Film Quality & Robustness

### Added
- Seven-mesh scene pipeline, with new original `enamel_cathedral`, `microbial_sanctuary`, and `dawn_alcove` geometry alongside the four city/orchid assets.
- First-party capsule-SDF presentation lettering: 60 vector glyphs including Latin text, 台北, and Chinese numerals 一–七 paired with Roman act numbers. No external font binary is required.
- Title and act motifs relocate below the right benchmark card in full telemetry mode, keeping the statistics panels clear; two extra layout captures cover this placement.
- Opt-in `boo_integration_tests --film-captures --no-activate --capture-dir <directory>` gate producing 68 native 2560×1440 captures, four montages, and a manifest across both editions, solos, and narrative cards. Checks include seek repeatability, finite HDR output, RT attribution, and clean-feed isolation.
- Opt-in `--film-stress --no-activate --capture-dir <directory>` gate with 224 default iterations, audio/memory/lifecycle measurements, and a synthetic graphics recovery receipt. `--require-debug-layer` fails when the D3D12 debug layer is unavailable; ordinary receipts explicitly distinguish unavailable warning validation from a clean debug run.
- Release and Debug Windows CI for native builds, CPU tests, cue/manifest validation, import audits, and installer lifecycle checks.

### Changed
- Glass shading uses single-ray geometry refraction with environment dispersion approximated separately. Raster presentation remains cohesive but does not reproduce full DXR geometry reflection or multi-bounce spectral transport.
- Score modulation uses integrated oscillator phase, with edition voice crossfades for smoother transitions and late seeks.
- Graphics recovery is limited to one teardown/recreation attempt. `--inject-device-lost` introduces a synthetic fault only after GPU work drains; it is not a physical TDR test.
- Native Win32/LZMS installation runs on a worker thread with cooperative Cancel and rollback. Existing configuration is preserved by default (`--replace-config` opts into packaged defaults), running apps and locked destinations are rejected, and native uninstallation remains available. App and installer use the static MSVC runtime.

Measured verification and hardware-specific limitations are recorded in the [Film Quality & Robustness Report](docs/quality_upgrade_report.md). Feature entries above describe implementation, not a claim that every hardware or debug-layer gate has passed.

## [1.0.0 — Milestone M10] — Portable Release & Complete Hardware Orchestra
### Added
- **M10 Single-App Native Installer & Portable Release**: Added `tools/installer/setup_main.cpp` (`boo_installer_stub.exe`, native Win32 + inbox `cabinet.dll` LZMS self-extracting installer/uninstaller) and `scripts/package_release.ps1` producing a single-file Windows installer `BooSahSah-Setup-win64.exe` (~`12.1 MB`) plus companion `boo-sah-sah-win64-portable.zip` around the unified single application executable `boo_sah_sah.exe` (`--validate-cues`, `--bench`, compiled `.cso` shaders, `.bmesh` geometry, `madame_n` IR model, compact `openvino\` NPU runtime sidecar, cues, configs, `USER_GUIDE.md`, `LICENSES.md`, `CHANGELOG.md`). Updated `scripts/run_smoke.ps1` with automatic `dumpbin.exe` discovery and full M0–M10 verification gates.
- **M9 Optional Signal Hijack Media & Webcam Ingest**: Added strictly opt-in `MediaIngestSource` (`--media-input <path>`, `--camera-input`, `--inject-media-fail`, runtime `[W]` webcam privacy kill-switch) using dynamically loaded `mfreadwrite.dll` (`IMFSourceReader`), audio-stream deselection, `[16..4096]` dimension bounds validation, `1280x720` BT.709 `NV12` resampling, `<USER_HOME>` path redaction, top-center crimson `"LIVE CAMERA"` HUD indicator (visible even when HUD is hidden), live H.264 encode+decode integration, and `SHADER SIGNAL` substitute fallback.
- **M8 Spout2 Clean D3D12 Sender & Live Show Polish**: Added zero-SDK `SpoutSender` (`--enable-spout`, `--disable-spout`, `--spout-name`, runtime `[O]` toggle) publishing `BooSahSah_Clean` (`BGRA8` shared D3D11/D3D12 texture + `SpoutSenderNames` shared memory) strictly from Pass-3 `CanvasClean` with zero HUD or caption contamination and non-blocking receiver-absent resilience.
- **M6 & M7 Six-Minute 7-Act Film, Two Editions, Captions & Combined Failover**: Implemented full `360.000 s` (`17,280,000` samples @ `48 kHz`) choreography across `assets/cues/film_360s.json` (now default in `config/default.toml`), exact narrative reveals at `00:36.000` (enamel-tooth city architecture), `02:55.000` (beneficial microbial ecology), and `05:42.000` (everyday oral-care dawn mirror + non-medical end card), 7-movement procedural score with `Family` / `Midnight` harmonic & caption variants (`[K]`, `--captions` / `--no-captions`), `--reduced-motion`, and mid-show single/multi-accelerator failover without timeline stalls.
- **M5 Madame N / Intel NPU Solo**: Authored deterministic `16 -> 32 -> 16 -> 10` OpenVINO IR stage-director MLP (`tools/gen_madame_n_model.py`, `assets/models/madame_n_director.xml/.bin`), dynamic `openvino_c.dll` loader (`OpenVinoDirector`) targeting explicit `"NPU"` (verified live on physical `Intel(R) AI Boost`) with `"CPU"` and `ScriptedDirector` fallbacks, non-stalling `5 Hz` `AsyncDirectorController`, `--inject-npu-timeout` & `[U]` runtime toggle, and 3D `solo_npu.json` stage.
- **M3 & M4 Standalone CUDA & Tensor Solos**: Upgraded live CUDA PTX simulation to `102,400–262,144` GPU-resident particles (`solo_cuda.json`, `8,192` HLSL linear substitute) with 5 morphing formations, and wired `solo_tensor.json` (`mma.sync.m16n8k16` 64-layer SIREN neural velvet dome + scalar HLSL substitute) and `solo_rt.json` (DXR mirror arch corridor + raster fallback) to dedicated 3D stages.

## [0.3.0 — Milestone M2] — 180-Second Three-City Trilogy & Visual Composition Revision
### Added
- Authored reproducible packed `.bmesh` hero geometry (`shanghai_trestle`, `shenzhen_evtol`, `taipei_101_hero`, `glass_orchid_hero`) and `TrilogyMeshRenderer` shared raster/DXR pipeline across `assets/cues/m2_trilogy_180s.json`.
- Refined Shanghai wet rail viaduct reveal, Shenzhen connected urban ground plane + closer articulated eVTOL tracking + day-to-night lighting transition, botanical Phalaenopsis Glass Orchid petal/sepal/labellum curvature, and unobstructed Taipei 101 + foreground Glass Orchid 176s finale composition.

## [0.2.0 — Milestone M1] — 60-Second Taipei Vertical Slice & Live Four-Pillar Attribution
### Added
- 4-pass HDR->RGB10A2 `CanvasClean` D3D12 renderer (`assets/cues/m1_taipei_60s.json`) with 112-instance dynamic DXR 1.1/1.2 inline `RayQuery`, live CUDA PTX vortex rain/pollen, live Tensor Core `mma.sync` SIREN caustics, live Hardware H.264 MFT round-trip, HUD telemetry, and isolated `canvasAbCompare` A/B split-screen comparison.
- Presentation-locked `IAudioClock::GetPosition` 48 kHz WASAPI synthesizer with 16 ms raised-cosine clickless crossfades and default-endpoint hot-migration.

## [0.1.0 — Milestone M0] — Baseline D3D12 Skeleton & Capability Honesty
### Added
- Zero-SDK `BASE_ONLY` CMake C++20 Windows 11 x64 skeleton, triple-buffered flip-model swapchain, `TimelineClock`, `QualityLadder`, `FallbackOrchestrator`, embedded emergency shader fallback, structured path-redacted logging, and standalone `boo_bench` / `boo_cue_validate` CLI tools.
