# Experimental Shenzhen rotor wash

`bash platform/mac-film-rotor-wash/verify.sh` builds and tests this isolated
Metal component. It is connected to the experimental film graph and does not
modify the verified Taipei preview. Temporary build products are removed on exit. Set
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

The experimental graph integrates this pass after scene HDR and combined
distance and before bloom/composite. It switches from ordinary particles to
rotor wash at the exact audio sample for 245s and returns at 275s. It compiles
`RotorWash.metal` as a separate Metal translation unit alongside the already
integrated `FilmParticles.metal`, sharing that unit's simulation and fragment
entry points. The component reuses a private particle buffer and requires a
single serial Metal command queue. Missing rotor shaders select an unchanged
rotor-free graph and report a fallback without disabling ordinary particles.
The Technologies panel reports rotor status after GPU completion; actual
onscreen presentation has not been verified in the locked session.

At 250s, the full graph changed 2,463 pixels at 640x360 with rotor wash enabled.
The codec graph's hardware and shader-fallback checks also passed with the pass
present. In an interleaved 1440p test on the M6, 30 serial offscreen graph
frames each measured GPU p95 3.29 ms without rotor wash and 3.35 ms with it;
serial wall p95 was 3.64 and 3.67 ms. This is one scene, not sustained or
presented playback. `BOO_PROFILE_ROTOR_INTERLEAVED=1` repeats the comparison.
