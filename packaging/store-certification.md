# Microsoft Store: certification and submission answers

Paste each block into the matching Partner Center field. Limits are Partner Center's: notes for certification 6,000 characters (the field allows 6,000), restricted capability justification 500.

> The repository is public. The privacy policy address below works once `PRIVACY.md` is on `main` (PR "License and public privacy policy"). Check it in a signed-out browser window before submitting.

## Notes for certification (Submission options)

```
2.4.2 builds on our 2.4.1 release with the Living-City Craft & Story Pack while keeping the core city pixel shader (m2_mesh.hlsl) 100% untouched for zero integrated-GPU register-pressure regression: (1) a raster-only Taipei basin low-poly horizon silhouette belt (14 frustum-culled sectors / 544 blocks) extending the mid-distance skyline toward the basin foothills during the Act 5 crown orbit; (2) story-synced conformal procedural media facade bands across 7 Shanghai, Shenzhen, and Taipei towers rendered through a dedicated SM 6.0 pixel shader (m2_facade_ps.cso, 2 new precompiled PSOs) shifting across Calm Contour, Signal Hijack, and Orchid Resonance narrative acts; (3) living river and waterfront activity including a Huangpu river cruiser with animated wake, a Shenzhen Bay patrol cutter with 4 IALA Region A channel buoys, and 22 gap-only Shenzhen waterfront traffic capsules; (4) layered distant airspace corridors (high-altitude Shanghai and Taipei jets plus autonomous Shenzhen commuter pods) and 17 synchronized 0.5 Hz warm-amber rooftop aviation warning beacons anchored deterministically onto tower roofs (with steady non-pulsing output under --reduced-flash and --reduced-motion); (5) Benchmark Protocol 4 (RC4, PT4, DLSS-Q4, Render test, Film tour) with refreshed RTX 5080 Laptop GPU references alongside immutable Protocol 1-3 history; and (6) retail DirectX 12 Agility SDK 1.621.0 (D3D12Core.dll), retail DXC 1.10.2611 SM 6.10 LinAlg Matrix neural shaders (automatic SM 6.0 fallback), and 40 fresh 2.4.2.0 read-only-safe (SQLite DELETE journal mode, zero -shm/-wal writes) shader_cache\*.psdb precompiled caches across NVIDIA (70/79 read-only startup hits on RTX 5080, 64/71 on RTX 4060), AMD, and Intel GPU families. Verified across RTX 5080, RTX 4060, Intel Arc integrated, Intel Iris Xe (0.9995x frame-time parity vs 2.4.1 plus a 30 s 2,134-frame zero-fault soak), and CPU/WARP (30 s zero-fault soaks on both test hosts). On shared-memory integrated graphics and WARP, the app enforces an 85% Windows DXGI memory-budget cap, starts in Lite when RAM or graphics memory is tight, lowers detail quietly within seconds if frames run slow, and keeps the window responding.

Press Q to cycle quality presets (shows the preset & active resolution). Press F (or Xbox Y) to explore (WASD / sticks to fly, F / B to return). Press Ctrl+B (or pause with Xbox A, hold Menu ~1 s, and release) to open the Run benchmark chooser and Results card (plain keyboard B runs the background hardware sweep). Press Xbox B in windowed Film to open the controller Exit confirmation. No account, ads, purchases or network connection; the camera is off unless the viewer presses W.
```

## Restricted capability: runFullTrust (justification, 500 characters at most)

```
BOO SAH SAH is a Win32 Direct3D 12 desktop app (C++). Full trust lets it use the GPU directly through D3D12/DXGI (with bundled retail Agility SDK D3D12Core.dll and read-only shader cache), play audio via WASAPI, and load optional GPU libraries (NRD, DLSS, Streamline, OpenVINO) from its own install folder. For a requested benchmark it launches its own executable in a local Windows job so an unresponsive worker can be cancelled. Saving is local only.
```

## Device capability: webcam

```
Declared for one optional effect that mixes the live camera into the film. Off by default; it starts only when the viewer presses W or uses the camera launch option. A red LIVE CAMERA label always shows while on, and W (outside Explore) turns it off. Pictures stay in memory; nothing is recorded, saved or sent, and the app's own F12 capture leaves the camera out. Windows also asks for permission first.
```

## Properties and policy fields

| Field | Value |
| --- | --- |
| Category | Entertainment (or Photo & video) |
| Privacy policy URL | `https://github.com/jbrick2070/boo-sah-sah/blob/main/PRIVACY.md` (required because of the camera capability) |
| Website | `https://github.com/jbrick2070/boo-sah-sah` |
| Support contact | `https://github.com/jbrick2070/boo-sah-sah/issues` (issues must be enabled on the repository) |
| Minimum hardware | Windows 11 (build 22000 or newer; 22H2+ recommended), x64, 4 GB RAM (8 GB recommended), Direct3D 12 GPU (Feature Level 11_0 or higher with Shader Model 6.0), stereo audio output. Required graphics: Intel Iris Xe, AMD Radeon Vega 8 or NVIDIA GTX 1050 or better (older Intel HD/UHD not supported) |
| Recommended hardware | A ray-tracing GPU (NVIDIA RTX, AMD RDNA 2 or newer, Intel Arc) for the full image |
| Copyright and trademark | (c) 2026 Jeffrey A Brick. Code MIT; soundtrack and cue sheets CC BY-NC 4.0. Scanned textures and models are CC0 (Poly Haven); see LICENSES.md |

## Age rating questionnaire (IARC)

Answer **No** to all of these: violence, blood, fear or horror themes, sexual content, nudity, profanity, drugs, alcohol, tobacco, gambling, simulated gambling, user-generated content, online interaction, location sharing, in-app purchases, unrestricted web access. Expected result: lowest rating (3+ / Everyone). The film is spy-noir in tone and non-violent.

## Before you press Submit

- [ ] The privacy policy address opens in a private (signed-out) browser window with no sign-in. The website and support links do too.
- [ ] The package display name is exactly the reserved name (`Boo Sah Sah`) and the identity values were pasted from Product identity.
- [ ] The MSIX was built with `make-msix.ps1` and installed once with `-Register`: the film plays, audio works, F12 saves a picture, W shows the LIVE CAMERA label and turns off.
- [ ] Run once with `--force-warp` for about 30 seconds (software renderer, like a reviewer's virtual machine): it must not crash or hang. If it cannot start, the notes above stay accurate (a message, then exit).
- [ ] Screenshots are real captures of this build, 1920x1080 PNG, at least the minimum the Store asks for.
- [ ] Every language in the manifest has a listing in `store-listing.md` (the Store asks for one per declared language).
- [ ] Submit with **Publish manually** or a date a day ahead, so you can look at the certified package before it goes live.
