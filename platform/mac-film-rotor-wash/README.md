# Experimental Shenzhen rotor wash

`bash platform/mac-film-rotor-wash/verify.sh` builds and tests this isolated
Metal component. It does not modify the existing player or verified Taipei
preview. Temporary build products are removed on exit. Set
`BOO_ROTOR_PROFILE=1` to measure the isolated 1440p pass.

The source switches ordinary particles to rotor wash during the Shenzhen act,
`245 <= t < 275` seconds. This component reproduces its six authored eVTOL
rotor hubs and tilted downwash axis, the cue-seeded 65,536-particle 16-step
Metal simulation, and the original velocity-driven airborne strands and
pad/canal contact ripples. It uses the source's standard detail: 1,440
instances submitted, with the shader selecting up to 768 meaningful quads.
The GPU output uses the existing particle fragment's additive RGBA16F HDR and
soft linear scene-distance occlusion.

The renderer currently uses the Family film, standard effects detail, full
motion and no live-audio bass modulation. The pure pose helper also exposes
source motion and bass inputs, but these controls are not wired to the
renderer. The Metal simulation is a source transcription, not CUDA or a
Windows runtime comparison. Reduced-motion playback, interactive quality and
Windows image parity remain unverified.

The tests check exact act boundaries and the original signal-hijack cue seed,
three-dimensional rotor transforms, six hubs and motion/radius limits. Twelve
GPU vertices spanning airborne strands, canal ripples and pad ripples match an
independent scalar transcription in `reference.py` within 0.000001. Four
neighboring strip endpoints match, and a missing rotor shader or invalid target
is rejected. At 640x360 with an artificial far-depth background, the
245/250/260/274s captures produced 1,918 / 1,948 / 3,352 / 2,467 pixels. Near
scene distance hid all output and a split near/far buffer hid the near half.
At 270s the authored camera looks toward the flyby and the test drew zero wake
pixels; no Windows capture is available to confirm that result. The test also
checks deterministic seeks and additive HDR over existing color. These images
are not whole-film or Windows comparisons.

On this M6, after warmup, 30 serial 1440p frames with an artificial far-depth
background measured GPU p95 of 0.141 ms at 250s and 0.148 ms at 260s, including
target clears, simulation and draw; CPU encode p95 was 0.022 / 0.024 ms. This
excludes the film graph, compositor, audio, presentation, and sustained thermal
behavior. It does not establish a playback frame rate.

For a future graph integration, compile `RotorWash.metal` as a separate Metal
translation unit alongside the already integrated `FilmParticles.metal`; it
uses that unit's simulation and fragment entry points without duplicating them.
Link `RotorWashRenderer.mm` with the existing shared cue/camera dependencies,
and call it after scene HDR and combined distance are available and before
bloom/composite. The output texture must be a renderable RGBA16F texture and
distance must be a shader-readable R32Float texture of equal dimensions. Use a
single serial Metal command queue because the component reuses a private
particle buffer. Its result distinguishes drawn, skipped and failed frames;
keep a particle-free fallback if setup fails. The current experimental film
graph continues to skip this act until that integration is made and verified.
