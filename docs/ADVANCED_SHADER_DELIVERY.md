# BOO SAH SAH — Advanced Shader Delivery (ASD) Preview

This build uses the real BOO SAH SAH film renderer with Microsoft **DirectX 12 Agility SDK 1.621.0 (Retail)** and an in-process **Device-Wide Default Explicit Precompiled Shader Database (`.psdb`)** (`ID3D12Device16::CreateShaderCacheSession1` in `FILE` mode + `ID3D12Device17::SetDefaultPrecompiledShaderCacheSession`).

- **No `d3dconfig`, no registry changes, no Administrator rights, and no Windows Developer Mode** are required to use the bundled shader cache.
- **On any Shader Model 6.0 hardware GPU or driver that does not match a bundled `.psdb`** (such as older Intel Iris Xe / UHD drivers or a different NVIDIA/AMD/Intel driver version than the bundled cache), BOO SAH SAH launches the full 3D film automatically through normal live shader compilation and reports the actual fallback status.
- **On WARP (`--force-warp`)**, BOO SAH SAH launches its procedural M0 software fallback picture and reports `fallback_unsupported` cleanly.

---

## Did This Launch Actually Use Precompiled Shaders?

### 1. Command-Line Diagnostics & Log (Complete Record on Every System, Including WARP)
From PowerShell inside the extracted folder:
```powershell
.\boo_sah_sah.exe --export-diagnostics asd-diagnostics.json --log-file asd-launch.log --duration-seconds 5 --mute
```
- **`asd-launch.log`**: search for `[ShaderCache]` for the single-line launch summary (`Precompiled shaders used: YES/NO/UNKNOWN`, GPU, display driver, PSDB hits / total startup pipelines, time to first frame with `, occluded` when the window was occluded/hidden, and DXR state).
- **`asd-diagnostics.json`**: inspect `runtime.precompiled_shader_cache`:
  - `used` (`true`, `false`, or `null` when the D3D12 statistics API is unavailable or an attached cache reports `0` hits with inconclusive unknown pipeline counts)
  - `status` & `status_summary`
  - `gpu`, `display_driver`, `adapter_family`, `d3d12_agility_sdk_version`
  - `psdb_hits`, `startup_pipelines_total`, `total_cache_missed` (`null` if statistics are unavailable)
  - `time_to_first_frame_seconds`, `first_frame_visible`, `cold_start`, `dxr_active`

To compare against live compilation without deleting `shader_cache\boo_sah_sah.psdb`, pass `--no-shader-cache` (or set `BOO_DISABLE_PSDB=1`).

### 2. Inside the Film (Results Window)
1. Extract this ZIP to any folder and launch `boo_sah_sah.exe`.
2. Press **`Ctrl+B`** (or on an Xbox controller, pause with **`A`**, then hold **`Menu`** for ~1 s and release) to open the **Benchmark / Results** chooser and run **Raster**, **Path tracing**, or **DLSS Quality** (plain keyboard **`B`** starts the background hardware sweep instead; **Film tour** and **Render test** focus on scene/frame scoring and omit the startup-time rows, and **Render test**'s **Save picture...** exports the rendered frame itself; WARP cannot run the hardware benchmark).
3. Inspect the Results card (or click **Save text...**):
   - **`PSDB`**: `Ran · 70 / 79` when the viewer launch used precompiled shaders, `Fallback · 0 / 79` when compiled live, or `Unavailable` when statistics were unavailable or inconclusive.
   - **`Cold start (s)` / `Warm start (s)`**: measured viewer time to first visible frame (shown on Raster / Path tracing / DLSS Quality).
   - **`GPU`**, **`Display driver`**, and **`Lighting`**: benchmark device, driver, and active lighting backend (`Ran · DXR · GPU` when hardware ray tracing ran).

---

## Bundled Shader Cache Targets & Known Limitations

- **Bundled caches (`shader_cache\*.psdb`, 40 GPU families):**
  - **NVIDIA GeForce (21 families, driver `621.47` / `32.0.16.2147`, compiler `4.603.14788.0`, `69 / 77` unique compiled pipelines each):**
    - Canonical `shader_cache\boo_sah_sah.psdb` (`NVIDIA_BLACKWELL_GB203` — live-verified on `NVIDIA GeForce RTX 5080 Laptop GPU`), plus per-family `shader_cache\boo_sah_sah.<ADAPTER_FAMILY>.psdb` for Turing (`TU102`–`TU117`), Ampere (`GA102`–`GA107`), Ada (`AD102`–`AD107` — live-verified on `NVIDIA GeForce RTX 4060 Laptop GPU`), and Blackwell (`GB202`–`GB20B`).
    - Up to `8` DXR 1.1 inline-`RayQuery` pipelines (7 ray-traced mesh/sky shaders + `froxel_fog_inject_cs`) are excluded on NVIDIA because `nvd3d12scx.dll` `4.603.14788.0` currently reports `RaytracingTier = 0` in offline DDI caps; those pipelines compile live through `nvldumdx.dll` (`8` on RTX 5080 where froxel fog is active by default, `7` on RTX 4060 where froxel fog is off by default) so ray tracing, volumetric froxel fog, and visual output remain 100% intact. Because startup creates some shared pipelines more than once across passes, total startup `CreatePipelineState` calls (`79` on RTX 5080, `71` on RTX 4060) can exceed the `69` unique entries stored in each NVIDIA `.psdb` (`70` PSDB hits + `1` D3D cache hit + `8` live = `79` on RTX 5080; `64` PSDB hits + `0` D3D cache hits + `7` live = `71` on RTX 4060).
  - **AMD Radeon (16 families, Adrenalin `32.0.32029.2010`, `77 / 77` pipelines each, compiled offline via `AMD.ASDCompilerPlugin`):** RDNA 3 / RDNA 4 / Strix / Phoenix / Hawk Point / Krackan / Gorgon Point (`AMD_NAVI31_gfx1100` through `AMD_GORGON_HALO_gfx1151`). Compiled offline; not yet live-tested on physical AMD hardware.
  - **Intel Arc / Core Ultra (3 families, driver `32.0.101.9256` / ABI `9250`, `77 / 77` pipelines each, compiled offline via `Intel.ShaderCompiler.D3D12`):** Battlemage (`INTEL_BMG`), Lunar Lake (`INTEL_LNL`), and Panther Lake (`INTEL_PTL`). Compiled offline; not yet live-tested on physical Xe2/Xe3 hardware (older Intel Iris Xe / UHD drivers automatically fall back to live compilation).
  - **Runtime selection:** Only one explicit PSDB can be active as the device-wide default at a time, so BOO SAH SAH queries `D3D12_FEATURE_SHADER_CACHE_ABI_SUPPORT` (`szAdapterFamily`), tries `shader_cache\boo_sah_sah.<ADAPTER_FAMILY>.psdb` first (mapping non-alphanumeric characters such as `:` to `_`), then `shader_cache\boo_sah_sah.psdb`, and falls back cleanly to live shader compilation whenever no bundled cache matches the active GPU or driver version.
  - **Declare the app identity before the first device.** `SetApplicationIdentity` has to run before the process creates any `ID3D12Device`, including the short-lived ones the capability probe makes. When it ran after them (2.4.2 to 2.5.0), the runtime kept no usable shader cache between launches, so the ray-traced pipelines that no `.psdb` covers compiled again on every start. `declareD3D12ApplicationIdentity()` does this once, and the unit test `AppIdentityPrecedesEveryDevice` guards the order.
  - **Agility SDK 1.621.0 + NVIDIA driver explicit-PSDB note:** Calling `ID3D12Device::CreateRootSignature` before creating the first PSO for a given root signature blob causes explicit-PSDB lookups for that root signature to miss; BOO SAH SAH therefore passes `D3D12_PIPELINE_STATE_SUBOBJECT_TYPE_SERIALIZED_ROOT_SIGNATURE` during explicit-PSDB startup and creates the bindable `ID3D12RootSignature` afterward (falling back to standard `CreateGraphicsPipelineState`/`CreateComputePipelineState` whenever no explicit PSDB is attached).
- **Measured results:**
  - **RTX 5080 Laptop GPU (`2.4.2.0`, driver `621.47`, read-only `attrib +R` `boo_sah_sah.psdb`, zero `d3dconfig`):** `70 / 79` startup `CreatePipelineState` calls served from explicit `shader_cache\boo_sah_sah.psdb` (`psdb-hits=70`, `psdb-missed-d3d-hit=1`, `total-cache-missed=8` live RayQuery pipelines; includes the 3 non-RayQuery startup-prewarmed froxel fog PSOs and 2 `m2_facade_ps.cso` media-facade PSOs; `0` `-wal`/`-shm` sidecars), cutting cold start from `43.07 s` (`--no-shader-cache`) to **`33.92 s`** (`-9.15 s`, `DXR: ACTIVE`, `FroxelFog` active).
  - **RTX 4060 Laptop GPU (`2.4.2.0`, driver `621.47`, read-only `attrib +R` `boo_sah_sah.NVIDIA_ADA_AD107.psdb`, zero `d3dconfig`):** `64 / 71` startup `CreatePipelineState` calls served from explicit `shader_cache\boo_sah_sah.NVIDIA_ADA_AD107.psdb` (`psdb-hits=64`, `psdb-missed-d3d-hit=0`, `total-cache-missed=7` live RayQuery mesh/sky pipelines; `0` `-wal`/`-shm` sidecars, `30.80 s` cold start, `DXR: ACTIVE`).
  - **RTX 5080 Laptop GPU (`2.4.1.0`, driver `621.47`, read-only `attrib +R` `boo_sah_sah.psdb`, zero `d3dconfig`):** `68 / 77` startup `CreatePipelineState` calls served from explicit `shader_cache\boo_sah_sah.psdb` (`psdb-hits=68`, `psdb-missed-d3d-hit=1`, `total-cache-missed=8` live RayQuery pipelines; includes the 3 non-RayQuery startup-prewarmed froxel fog PSOs; `0` `-wal`/`-shm` sidecars), cutting cold start from `39.73 s` (`--no-shader-cache`) to **`30.99 s`** (`-8.74 s`, `DXR: ACTIVE`, `FroxelFog` active).
  - **RTX 5080 Laptop GPU (`2.4.0.0`, driver `621.47`, fresh-extraction zero-config package):** `65 / 73` startup pipelines served from `shader_cache\boo_sah_sah.psdb` with zero `d3dconfig` overrides (`31.62 s` cold start vs `40.24 s` with `--no-shader-cache`, `DXR: ACTIVE`, `FroxelFog` active). Earlier matched cold A/B benchmark (3 interleaved OFF/ON pairs): **`5.46 s` average cold-start reduction** (`40.90 s` -> `35.44 s`; non-RT shader phases `14.86 s` -> `4.84 s`).
  - **RTX 4060 Laptop GPU (`2.4.1.0`, driver `621.47`, read-only `attrib +R` `boo_sah_sah.NVIDIA_ADA_AD107.psdb`, zero `d3dconfig`):** `62 / 69` startup `CreatePipelineState` calls served from explicit `shader_cache\boo_sah_sah.NVIDIA_ADA_AD107.psdb` (`psdb-hits=62`, `psdb-missed-d3d-hit=0`, `total-cache-missed=7` live RayQuery mesh/sky pipelines; `0` `-wal`/`-shm` sidecars, `31.51 s` cold start, `DXR: ACTIVE`).
  - **RTX 4060 Laptop GPU (`2.4.0.0`, driver `621.47`, fresh-extraction zero-config ZIP):** live-verified via `shader_cache\boo_sah_sah.NVIDIA_ADA_AD107.psdb` with zero `d3dconfig` overrides and `DXR: ACTIVE`.

---

## Redistributed Runtime Components & License Terms

By downloading, extracting, or using this release archive, you accept the applicable license terms bundled inside the package (`LICENSE`, `LICENSE-ASSETS.md`, `LICENSES.md`, and `D3D12\LICENSE.txt`).

Every third-party runtime file included in this archive is redistributed under its retail license:
- `D3D12\D3D12Core.dll` — Microsoft DirectX 12 Agility SDK `1.621.0` Retail (`D3D12\LICENSE.txt`, permitted by `distributable files.txt`). Although `distributable files.txt` also lists `d3d12SDKLayers.dll` and `d3dconfig.exe`, this release omits both by design to keep the production footprint minimal; preview Agility SDK binaries and `D3D12StateObjectCompiler.exe`/`.dll` are non-redistributable and are never bundled.
- `nrd\NRD.dll` — NVIDIA Real-Time Denoisers (`nrd\LICENSE-NVIDIA-NRD.txt`).
- `dlss\nvngx_dlss.dll`, `dlss\nvngx_dlssd.dll` — NVIDIA DLSS production binaries (`dlss\LICENSE-NVIDIA-DLSS.txt`).
- `streamline\*.dll` — NVIDIA Streamline production binaries (`streamline\license.txt`, `streamline\3rd-party-licenses.md`).
- `openvino\*.dll` — Intel OpenVINO C runtime (`openvino\LICENSE-OpenVINO-Apache-2.0.txt`, when present).
- Full provenance and attribution: see `LICENSES.md`.
