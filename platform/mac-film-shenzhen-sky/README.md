# Experimental Shenzhen night sky

This module ports the Family film's Shenzhen Signal Hijack sky for 245–275
seconds. The source renderer uses act 1, zero daylight, city-exterior glow,
no sun override and no sanctuary spotlight haze. The shader translates its
scattering sky, Shenzhen sun bearing, city warm/cool glow and full-detail
curved cloud layers into Metal. It interpolates the two adjacent original sky
table knots: normalization puts the Shenzhen sun slightly above -6.5 degrees.
The generated packed tables are checked against the original HLSL source.

The cloud tensor tint is fixed at the neutral 0.5 value. Cloud shadows on the
scene, atmospheric/froxel effects, original scene materials and lighting,
other editions, interactive overrides and full-film parity remain incomplete.
This is a background, not the full Shenzhen scene. Missing shader compilation
selects a neutral background and is reported. The graph uses the source's
3200-unit far background distance; regular scene meshes and rotor wash draw
on top of it before bloom and composite.

Run `bash platform/mac-film-shenzhen-sky/verify.sh` for six GPU sky and four
cloud samples compared with independent double-precision source-formula
calculations and a 250-second authored-camera offscreen render. On this Mac,
the sampled maximum errors were 0.00000739 for the sky and 0.00000110 for
clouds; the image had varied finite pixels and uniform 3200-unit distance.
`platform/mac-film-integration/verify.sh` checks the 245/275 boundaries,
combined depth and missing-shader fallback. At 250 seconds, the actual
640×360 graph changed 72,782 pixels against its neutral-background fallback.
A 250-second wired Windows raster capture comparison showed whole-frame
8-bit sRGB RGB MAE changing from 40.948 (neutral) to 31.316 (sky). See
`evidence/README.md` for provenance, images and limits. These are single-time
checks; they do not establish sustained performance, presented playback or
image parity.
