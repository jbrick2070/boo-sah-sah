# Experimental HDR film-mesh integration

`bash platform/mac-film-integration/verify.sh /tmp/boo-film-integration.png`
builds and tests an isolated offscreen render graph on the Mac. It does not
change or replace the working Taipei preview. Temporary build files are removed
on exit; the requested PNG remains for inspection.

This graph uses the film camera and original textured city and hero meshes.
Some intervals still use the existing procedural Taipei scene as the HDR
background and linear ray-distance source; the routes described below replace
it where source-derived backgrounds are available. During the
early dawn transition (`335.5 <= t < 338.5`), it instead clears to a neutral
slate placeholder and a far distance of 1000 units. This avoids using unrelated Taipei geometry as an
occluder for the available meshes. It is not the original scene background or an
accurate replacement for missing environment geometry. The graph copies the
background distance target. The
mesh pass loads the HDR target, depth-tests mesh triangles, rejects fragments
behind the procedural scene's ray distance, and writes surviving mesh distance
to the copied target. Bloom and the film composite then consume the combined
HDR and distance before producing the captured image.

During the Shanghai river insert (`82 <= t < 90`), the graph renders the
source-derived Family night sky and clouds, using river scene time and a
3200-unit far distance. A missing shader selects and reports the neutral
fallback. At 86s the sky changed 100,690 final pixels versus neutral at
640×360; whole-frame 8-bit sRGB RGB MAE against a single wired Windows raster
frame changed 27.330 to 19.498. This is a single offscreen comparison, not
full-scene parity or playback verification. Tensor tint uses a neutral
fallback, and water, city lighting, optional volumetric fog, cloud shadows,
birds and vessels remain incomplete. See `platform/mac-film-shanghai-sky/README.md`
and its evidence note for source/reference checks and capture provenance.

During `245 <= t < 275`, the graph uses the source-derived Shenzhen night
scattering sky, city glow and clouds; a missing shader selects and reports the
neutral fallback. At 250s this changed 72,782 final pixels at 640x360 versus
the neutral background. Cloud tensor tint remains a neutral fallback, and
scene materials, cloud shadows and other effects are incomplete. A single
Windows raster frame comparison found whole-frame RGB MAE 40.948→31.316
(8-bit sRGB code values); see `platform/mac-film-shenzhen-sky/evidence/README.md`
for provenance and limits.

During `90 <= t < 245`, the graph uses the Family night-scattering sky and
source procedural cloud layers. Two spotlight-haze formulas run only at
`150 <= t < 195`, as in the source. The background
writes the original 3200-unit far distance. The spotlight mood defaults to source
`FrameContext` values and can receive the opt-in player's partial director
pilot; cloud tensor tint uses a neutral fallback. Director effects on geometry,
cloud shadows and surface lighting are not integrated. If the sky shader is unavailable, the neutral fallback is
selected and reported. The standalone source/reference and graph tests cover
route boundaries, far depth, missing-shader fallback and final image differences.

At 175s, the sky changed 42,942 final pixels at 640x360. A single-frame Windows
raster reference, transferred over the direct wired link, showed the top-left
sky region's display-referred RGB MAE changing from 56.41 to 3.24 code values;
whole-frame MAE remained 32.86 after the change. The Windows image includes a
delivered case, transmissive flower and richer lighting that the Mac still
lacks. See `platform/mac-film-sanctuary/evidence/README.md` for capture
provenance, images and the exact comparison; this is not film parity. On the M6,
interleaved 1440p offscreen tests at 175s measured 2.65 ms GPU p95 for the
neutral fallback and 2.96 ms for the sky across 30 serial frames each. This is
a single time point, not sustained or presented playback;
`BOO_PROFILE_SANCTUARY=1` repeats it.

At `338.5 <= t < 360`, the graph uses the dawn gradient, sun glow,
disc, procedural clouds and HDRI window blend from `skyImpl` in `m2_mesh.hlsl`, with the source
sky distance of 3200. It loads all nine mips and three slices of the original
RGBA16F `pbr_ibl_env.btex`; a missing or invalid environment selects the source
neutral fallback and is reported in the Technologies panel.

The part-237, material-40 dawn windows are deferred while opaque geometry and
sky render. The graph snapshots their HDR and distance, then draws the window
against the retained mesh depth. The partial glass shader uses the source's
low-iron absorption, Fresnel and environment-reflection terms. It samples the
unshifted scene at the current pixel, as for the source flat pane; unlike the
Windows shader it does not gather four distance taps. Reflection, normal-map,
cloud-key lighting and glass-over-glass behavior remain incomplete. If the
snapshot textures cannot be allocated, the graph retains opaque windows and
reports that fallback. Other glass materials and the part-238 shower are not
ported to this deferred pass.

At 350 seconds on this M6, the deferred window made the sky and city visible
through the pane. Controlled 640x360 tests rejected every fragment behind near
scene-distance and hardware-depth occluders and rendered 70,735 window pixels
against far backgrounds. The final image differed from the opaque fallback at
99,467 pixels. The tests also compare source-formula HDRI and glass results and
check uploaded environment texels against the original BTEX. These are not
Windows image comparisons. The full-detail sky cloud path translates the source curved cloud layers,
noise, slopes, wind, wisps and dusk/dawn lighting. Its tensor-field tint uses
a neutral 0.5 fallback; cloud shadows on geometry, sanctuary shafts on
surfaces and atmospheric fog remain unported. Material/lighting parity remains incomplete.
At 350s, clouds changed 80,272 background pixels and 46,490 final pixels at
640x360. Five cloud noise and sky samples agree with the separate
`platform/mac-film-dawn/reference_clouds.py` double-precision evaluation to
within 0.000001; the test also verifies the panorama mask and depth routing.

The 295–301 second orbital insert uses a Metal translation of the original
screen-space orbital shader, writes the source's 3200-unit distance, suppresses
ordinary scene meshes and then uses the same bloom/composite graph. It has not
yet been compared with a Windows reference capture.

The verifier checks the route boundaries and reads back the actual background
depth to verify the far clear across the fallback intervals, the 3200-unit dawn
sanctuary, Shanghai and Shenzhen distances, and retained Taipei
foreground depth at 48 seconds. It checks controlled near/far occlusion against the mesh
shader at 48, 86, 175, 250 and 350 seconds, compares each final image with and
without meshes, and repeats the 48-second capture. The dawn shader is compared against six
independently evaluated source-formula direction/time samples; a background-only
capture verifies the route produces nonuniform pixels. The requested image is from
250 seconds; `.shanghai.png` and `.shanghai-neutral.png` contain the 86-second sky and its fallback; `.orbital.png` contains the 298-second cutaway. `.microbial.png` and `.dawn.png` sidecars contain the 175- and
350-second graph, and matching `-background.png` sidecars contain mesh-disabled
reference captures. These are render-graph checks; the separate single-frame
Windows comparison is documented above.

The experimental graph also dispatches the source-derived Metal particle
simulation and additive rain/mote draw after mesh/glass and optional partial
shadows, using the combined linear scene distance before bloom and composite.
The player passes the audio clock's exact sample for cue selection and reports
GPU-completed, skipped and fallback statuses separately. Shanghai and orbital
intervals skip this source pass; Shenzhen switches to the separately verified
source-derived rotor-wash pass. Missing particle shaders or cue data select an unchanged
particle-free graph. The verified Taipei preview is untouched.

Full-graph tests cover 21 exact cue and insert boundary samples, source particle
counts, missing-shader and missing-cue fallback, and active/fallback image
comparisons. The 245s and 275s exact-sample checks also verify the rotor-wash
switch and a missing-rotor shader fallback that leaves ordinary particles
available. At 640x360 particles changed 10,517 final pixels at 48s, 14,558 at
220s, and 10,513 at 48s with the earlier static partial shadows. These
figures predate the animated-orchid fallback. On the M6, after warmup, 30 serial
1440p offscreen frames at 48s measured 12.57 ms GPU p95 without particles and
12.74 ms with them; at 220s, 9.77 and 10.09 ms. With particles at 350s p95 was
2.80 ms. These are single-time offscreen graph results, not actual playback or
sustained performance. `BOO_PROFILE_PARTICLES=1` repeats this measurement.
At 250s, rotor wash changed 2,463 final pixels at 640x360. A separate
interleaved 1440p 30-frame offscreen comparison measured 3.29 ms GPU p95 with
rotor wash off and 3.35 ms on; this is a single scene and not playback timing.
The codec graph test passed with the rotor pass present.
Windows CUDA output and images have not been compared. See
`platform/mac-film-particles/README.md` for simulation and rendering limits.

The optional partial ray-shadow experiment is currently in an explicit
fallback because its static geometry no longer matches the moving main orchid.
The verifier checks that requesting it leaves the 48- and 82-second baseline
frames unchanged. See `platform/mac-film-ray-shadow/README.md`. Set
`BOO_PROFILE_DAWN=1` to compare the dawn scene with and without the deferred
window. On the M6, 30 serial 1440p offscreen GPU frames at 350s measured 5.00 ms p95
(2.78 ms median) for the window and clear sky, and 5.28 ms p95 (2.87 ms
median) with clouds. These noisy single-scene measurements do not establish
end-to-end playback speed.

Outside those placeholder, sanctuary-sky, Shenzhen-sky, dawn-sky, and orbital windows, the background remains the old 60-second
procedural Taipei slice, evaluated with a different camera; it is not the
original seven-act scene. A film-only build transformation removes the prototype
flower SDF from all seven inlined scene queries, so it no longer overlaps the
authored orchid mesh. The preview shader and verified preview are unchanged;
the transformation pins and checks its input hash so translation changes require
review. Other prototype geometry, including the stem and walls, remains and may
not match the source film. At 48s the final graph differed in 49,267 pixels from
the prototype-flower version at 640×360. The 95s and 105s graph checks confirm
that the night-sky route is independent of that prototype shader and that the
authored meshes remain visible. See `evidence/README.md` for the earlier 95s
before/after and the Windows 105s comparison, including their limits. The night sky and dawn routes remove previously
observed Taipei prototype background obstructions, but those scenes remain visually incomplete;
the missing prototype walls are not a substitute for restoring any authored geometry.
The meshes use albedo, normal and ORMT inputs, the
original isotropic direct-GGX body and a diagnostic light, not the complete
original lighting model, general glass, or complete animations and scene ray tracing. Missing
environment geometry can no longer incorrectly hide these meshes, but it also
cannot occlude meshes that should be hidden. The hard fallback boundaries are
not validated against the original transition design. The
full film, actual playback, complete soundtrack behavior, HDR output and image
quality parity remain unverified. A single-time 1440p offscreen measurement does
not establish presented or full-film performance.


The opt-in codec wrapper has an offscreen graph check in `verify.sh` (run it with `bash`). At 250 seconds its forced shader substitute changed 221,009 pixels, the 19% cue monitor changed 8,417 pixels within its rectangle and none outside, and the 245/275 second boundaries and seek invalidation passed. A hardware-decoded frame from the incomplete scene measured 32.02 dB RGB PSNR against the clean 640×360 output, including conversion to and from 720p. With `BOO_PROFILE_CODEC=1 BOO_CODEC_SAMPLES=120`, paced 1440p runs measured GPU p95 5.54 ms off, 5.77 ms shader fallback, 5.80 ms with the previous mailbox flow and 5.81 ms with same-buffer replacement. Both mailbox flows used hardware for all 120 frames; replacement accepted 120 submissions. The feature is off by default, and late frames can still use the shader fallback. These are single-scene offscreen results, not proof of full-film or onscreen frame rate.
