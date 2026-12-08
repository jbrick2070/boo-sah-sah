# Film scene integration handoff

The `FilmMeshRenderer` component draws the original textured orchid, selected
enamel cathedral parts, Taipei kit, surveyed basin, Shenzhen eVTOL kit, and
Shanghai trestle, generated police helicopter, microbial sanctuary and dawn
alcove into an existing Metal
render encoder. It is an integration building block, not a
playable film. The 175- and 350-second captures in `verify.sh` are deliberately isolated
on a plain background; its lighting and apparent material finish are not the
Windows reference. The actual material test confirms only that the uploaded
albedo changes the pixels, not that the compressed samples or color match the
Windows image within a measured tolerance.

## Upstream scene structure

- `src/render/trilogy_renderer.cpp` loads the Shanghai, Shenzhen, Taipei, and
  orchid BMESH kits and enamel/microbial/bathroom hero meshes. Its
  `isPartActiveInShow` selects kits and hero parts at film times. Its `transform`
  function applies per-kit and per-part choreography, baked physics, and
  animation; an entire kit cannot generally share one transform. The current
  component implements the orchid's whole-kit placement, cathedral part
  activation and translation, Taipei's base kit and dawn-finale transform, and
  the Shenzhen eVTOL pose and six rotor transforms. At 82–90 seconds it selects
  the river insert camera, Shanghai kit, and generated police helicopter with
  sourced pose and rotor transforms. Microbial parts use the original baked
  iris-vane tracks when present with a fixed neutral director value; dawn parts
  use their authored rise. The 295–301 second screen-space orbital insert
  suppresses ordinary meshes and is handled by `mac-film-orbital`. It does not yet include
  all deformation, material, generated city objects or physics.
- The Taipei kit uses a 0.080 scale and a translation near `(18.5, 0, 60)`;
  its late bathroom placement changes. The component uses the matching relief
  asset for the known kit CRC, but still renders the kit's original static city
  blocks. Windows replaces some of those blocks with additional instances
  generated from `src/render/city_modules.cpp`, selected by LOD and culled in
  `trilogy_renderer.cpp`. Loading the tower mesh alone will not reproduce the
  city or skyline.
- `assets/shaders/m2_mesh.hlsl` uses mesh material and part IDs, original UVs,
  BC7 albedo/alpha, BC5 normals, BC7 ORMT, HDR environment maps, a multiple
  scattering LUT, local probes and city lights. Its raster and inline-ray paths
  share substantial material logic. The new component samples albedo, normal
  and ORMT arrays and includes the isotropic direct-GGX body. It does not use
  albedo alpha or port the remainder of the upstream material/lighting model.
- The authored full-film camera is `evaluateShowCamera` in
  `src/render/m1_scene.cpp`. `assets/cues/film_360s.json` and the shared audio
  synthesizer carry the timing contract; `platform/mac-film-core/run-tests.sh`
  checks cue boundaries, seeks, and the complete procedural score.

## Remaining integration work

1. Give the film renderer its own HDR color, scene-distance, and depth targets.
   The Taipei preview currently renders a fullscreen scene and writes distance
   separately; drawing an orchid over its completed composite without shared
   depth, HDR and post-processing would give incorrect occlusion and lighting.
   Encode mesh draws before bloom and film composite, preserving those buffers.
2. Extract and port per-submesh activation, transforms, city instance/LOD and
   animation rules without changing the Windows implementation. Add the rest
   of the source meshes, textures and explicit fallbacks, then compare frames
   at authored shot times to Windows captures, including cuts and finale.
3. Port the material and lighting shader paths, alpha handling, normal and ORMT
   sampling, environment lighting, transparent glass and post effects. Validate
   compressed texture sampling and color management against a trusted CPU or
   Windows reference. The existing asset verifier establishes upload/readback
   integrity and only samples the uncompressed city-room atlas.
4. Implement scene ray tracing and path tracing using actual scene geometry,
   particle simulation, director inference, codec effect integration and clean
   output. Each needs its own runtime evidence; the existing triangle ray probe,
   prepared encoder and tensor caustic probe establish narrower facts.
5. Integrate the complete seven-act transport, audio-device behavior, editions,
   captions, controls, resizing and asset packaging. Verify continuous playback,
   seeks, low-space behavior, frame time and image quality on this M6, then run
   Windows regressions against the reconciled checkout.

These are outstanding engineering tasks, not a list of features already in the
Mac app. The isolated renderer uses no fake acceleration and should not be
reported as complete scene rendering or as a usable full-film release.
