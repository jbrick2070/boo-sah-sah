# Experimental sanctuary sky

`bash platform/mac-film-sanctuary/verify.sh` builds and tests the isolated
Metal sky; the experimental film graph also compiles and tests it through
`platform/mac-film-integration/verify.sh`. The verified Taipei preview is not
changed. Temporary build files are removed on exit.

For `90 <= t < 245`, the Family source renderer uses
act 2, zero daylight, no sun override, and a non-exterior sky. The sanctuary
spots are enabled only at `150 <= t < 195`. The Metal
shader specializes the source night-scattering lookup to that sun: its actual
normalized elevation is below the first -6.5° table knot. `SkyTables.metal`
contains the first 72 packed Rayleigh and Mie entries from
`assets/shaders/m2_mesh.hlsl`; `generate_tables.py --check` checks them against
the source. It translates the night haze, Family city glow, full-detail curved
cloud layers, and the two source spotlight-haze functions. The fragment writes
RGBA16F HDR and the source's 3200-unit far scene distance before the shared mesh
and particle passes. A GPU cue test verifies spotlight haze immediately before,
at and after both boundaries.

The spotlight mood defaults to source `FrameContext` values (light tension
0.5, bloom 0.35, spectral shift 0.5). An opt-in experimental player pilot can
feed the three corresponding director values to the haze. The
cloud tensor tint uses neutral 0.5. Source cloud shadows and spotlight effects
on geometry, full materials, atmospheric/froxel effects, other editions,
interactive changes, and full-film visual parity remain unported or unverified.
If the shader is absent, the graph retains its previous neutral fallback and
reports it in Technologies. Shanghai, Shenzhen and early-dawn neutral routes
are unchanged. Replacing the unrelated Taipei prototype background at 90–245s
removes its false scene geometry, but does not restore missing authored architecture
or complete scene lighting.

The standalone test checks source-table drift and compares six sky directions,
six spotlight-haze rays and four cloud samples against independent scalar
source-formula calculations in `reference.py`. On the M6 the largest errors
were 0.00000012, 0.00000003 and 0.00000119 respectively. It also renders the
actual 175s camera offscreen and verifies finite, nonuniform HDR output and a
3200-unit background distance. The full graph verifies interval boundaries,
missing-shader fallback, combined scene depth, and a 42,942-pixel final-frame
change versus the neutral background at 640x360.

A single wired Windows 175s Family raster screenshot and the Mac before/after
captures are retained as compact 640x360 evidence in `evidence/`. The
upper-left sky region's display-referred RGB MAE changed from 56.41 to 3.24
8-bit code values; whole-frame MAE remained 32.86 after the change. The Windows
image has a delivered case, transmissive flower and much richer lighting not
present in the Mac capture. The comparison is one time point with different
renderers and internal resolution; it does not establish scene, animation,
path tracing, or whole-film parity. See `evidence/README.md` for provenance,
ROI, exact images, method and limitations.

At 175s on the M6, interleaved 1440p offscreen full-graph tests of 30 serial
frames each measured GPU p95 2.65 ms with the neutral fallback and 2.96 ms
with the sky, with serial wall p95 3.25 and 3.47 ms. This is a single time
point and does not establish presented or sustained playback performance. Use
`BOO_PROFILE_SANCTUARY=1` with the integration verifier to repeat the test.
