# Experimental full-film particles

`bash platform/mac-film-particles/verify.sh` builds and tests an isolated Metal
particle layer. It is integrated into the experimental film player and does
not change the verified Taipei preview. All build products are temporary. Set `BOO_PARTICLE_PROFILE=1` for an
offscreen 1440p timing sample.

The component reads and validates the original `assets/cues/film_360s.json`
and uses its act-specific deterministic seed, the original film camera,
reveal, pulse, Family edition and standard effects detail. It dispatches the
16-step Metal transcription verified in `platform/mac-particle-probe`, then
draws the original source-derived six-vertex rain filaments and faceted motes
with additive RGBA16F HDR output and the original soft linear scene-distance
occlusion. This is Metal computation, not a CUDA runtime or CUDA hardware.
The baseline uses 65,536 particles outside the mutiny and 102,400 in mutiny,
matching the source's default budget clamps. The timeline helper can evaluate
other effects-detail/budget values, but the renderer currently uses the Family,
standard-detail defaults.

The source suppresses ordinary particle draws during the Shanghai river insert
and orbital cutaway. The experimental graph switches to the separately ported
Shenzhen rotor-wash pass from 245 to 275 seconds; this ordinary particle
component remains skipped during that interval. It does not currently perform tiled rendering, AOVs, Midnight
edition playback, interactive quality changes, or source live-audio modulation.
No Windows runtime CUDA output or Windows reference images have been compared.
The wider film's missing geometry and lighting can change particle occlusion and
appearance, so this is not full scene parity.

`FilmParticleRenderer` takes the film HDR and R32Float linear scene-distance
textures after opaque/glass/shadow rendering, and encodes compute and additive
draw before bloom/composite. It currently reuses a private particle buffer;
call it only from one serial Metal command queue. Its cue loader uses the
existing temporary macOS adaptation of the shared cue parser in the verifier;
a player integration must link that adaptation and the shared camera/city
helpers. The experimental graph calls it after partial shadows and before bloom. When
partial-shadow HDR is shader-only, the graph copies it into the original HDR
render target before the additive draw. Its result distinguishes a drawn frame,
a skipped interval and a resource/setup failure for technology status. The
player reports the status of its latest GPU-completed frame; actual onscreen
presentation remains unverified in the locked Mac session.

The test checks cue seeds and transitions at exact sample boundaries, normal
and mutiny budgets, excluded intervals, the source rain billboard and energy
calculation, rain and crystal-mote fragment shading, soft-depth behavior,
additive HDR preservation, finite output and repeat-seek determinism. With a
uniform far-depth test background at 640x360 on the M6, the 48/175/220/350s
frames drew 11,307 / 28,621 / 29,979 / 867 pixels. A near-depth texture hid all
particles; a split near/far texture hid the near half while preserving the far
half. GPU source-formula sample differences were below 0.000004. The separately
run simulation verifier checked 196,992 CPU/GPU particle-field comparisons;
its largest observed difference was 0.0000098. These comparisons are CPU source
transcriptions, not Windows captures.

At 220s, 30 serial 1440p offscreen frames after warmup measured 1.216 ms median
and 1.222 ms p95 GPU for clear, 102,400-particle simulation and drawing; CPU
encode p95 was 0.033 ms. The scene depth was uniformly far and the actual film,
bloom, display, audio and sustained thermal behavior were not measured, so
these results do not establish presented frame rate.
