# Isolated film diffuse-path component

This is a reusable **experimental component**, not part of the player or the
film graph. It evaluates the source-derived diffuse-path experiment from
`platform/mac-path-probe` on the original orchid and cathedral geometry at
exactly 48 seconds. Its API accepts an RGBA16F HDR image and R32F linear ray
distance, and returns a component-owned RGBA16F texture. It traces an authored
camera ray against the snapshot and only changes a pixel when its closest hit
agrees with the supplied scene distance; other pixels pass through unchanged.
The output preserves the input alpha. It requires Metal ray tracing and BC
texture support, the original assets and `filmDiffusePath` in the supplied
Metal library. Initialization returns an error if they are unavailable;
unsupported times return the input texture unchanged.

The output is an **additive diagnostic**: the sampled receiver reflectance times
the path result is scaled by 0.15 and added to the input HDR. This keeps existing
RGB values but can count ambient illumination twice. The 0.15 coefficient is
an arbitrary visualization control, not a source-derived lighting value. **Do
not connect this version to the player as film lighting.** The upstream shader
replaces its separately computed diffuse IBL with path irradiance according to
`pathWeight`; it does not simply add the path result on top of existing IBL.
Correct integration first requires the film graph/material pass to expose the
receiver's source-compatible diffuse IBL term and material response separately
from direct, emission and other ambient terms. The integration can then replace
or blend only that term, retain direct and emission unchanged, and compare full
frames and timing against the Windows output. Accurate receiver normals,
alpha-tested intersections, animated and omitted geometry, source procedural
sky, emission, cloud attenuation, and source sampler behavior also remain open.
The depth agreement test protects nearer unsupported geometry, but does not
make omitted geometry cast rays or prove material and lighting parity.

The component uses one temporal seed per call. It does not accumulate, denoise,
or reproject; animated seeds produce visible noise. Its single supported
snapshot is a safety boundary, not a playback interval. The caller must encode
and consume the component-owned output on the same queue supplied at init,
without concurrent use; an encoding or input error must be handled by retaining
the original HDR image. It intentionally does not edit shared graph, mesh,
player, or build files.

Run `bash platform/mac-film-path/verify.sh` for a standalone GPU test. An
optional output path writes a 320×180 PNG of the diagnostic component over a
constant HDR fixture, not a film frame. Builds and test resources otherwise
live in a temporary directory and are removed automatically. The test checks a
missing-shader initialization error, supported and unsupported times, a
repeatable seed, a different temporal seed, finite output, unchanged alpha,
nondecreasing HDR, and an occluding strip that must stay unchanged. A recent
M6 run changed 20,405 fixture pixels, varied 22,962 between seeds and left
7,200 nearer-depth strip pixels unchanged. The separate source probe contains
CPU path-intersection and texture-sampling checks; this test does not reproduce
a full independent radiance reference or a real graph output.

Set `BOO_FILM_PATH_PROFILE=1` to measure 30 warmed 1440p GPU commands; this
includes generating the test depth fixture as well as the component, but omits
AS creation and the rest of the graph. A recent M6 run measured 5.33 ms p95.
This is not a full-frame or sustained playback measurement, nor grounds for a
release quality default. Run `bash platform/mac-path-probe/run.sh` to repeat
the underlying source-material and CPU-reference checks.

The 48-second ray geometry in this experiment predates the main-orchid motion
port and does not match the current raster pose or planter instances. It must
not be integrated into the current film graph without replacing and validating
that snapshot.
