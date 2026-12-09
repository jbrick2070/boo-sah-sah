# Experimental sanctuary orchid glass

For the sanctuary interval [150,195), the experimental graph defers the orchid BMESH material 3 and 4 submeshes until opaque HDR color and linear distance have been rendered. It snapshots those two textures, then draws crystal and celadon glass against the snapshot using the shared depth attachment. If the optional glass pipeline or snapshot cannot be allocated, or if the pass is disabled for verification, the ordinary opaque mesh path remains in use. Other film intervals retain the previous rendering.

`FilmMesh.metal` ports the source `m2_mesh.hlsl` crystal/celadon Beer absorption, fallback optical thickness, body scatter, edge rim, nectar color and Fresnel reflection mix. It samples the opaque scene at the same pixel and the original night environment texture for a partial reflection. It does **not** yet port shifted screen-space refraction and its four-tap depth rejection, multilayer glass, normal-mapped glass, 3D thickness, procedural sky reflection, source stage/direct lighting, thin-film iridescence, dispersion, neural caustics on the glass, audio modulation, or the complete Windows material. Reflectance and overall appearance remain approximate. The pass is limited to this interval pending wider scene and performance verification.

The mesh verifier compares two GPU material evaluations with independent CPU-derived values. The integrated graph verifier checks the interval boundaries and explicit opaque fallback, and verifies both hardware depth and copied scene-distance occlusion: at 175s a near surface hides all glass fragments and a far background exposes 19,680 pixels. The enabled pass changed 21,814 final pixels versus the opaque fallback. Existing dawn window, particles, scene routing, codec, and partial-shadow regression checks also passed. Run:

```
bash platform/mac-film-mesh/verify.sh /tmp/orchid-mesh.png
BOO_PROFILE_ORCHID=1 bash platform/mac-film-integration/verify.sh /tmp/orchid-graph.png
FILM_PLAYER_APP=/tmp/BooOrchidGlassTest.app bash platform/mac-film-player/build.sh
```

In one 1440p 175s offscreen run on the M6, 30 serial full-graph GPU frames measured median/p95/max 2.85/4.84/5.66 ms for the opaque fallback and 3.11/3.15/3.53 ms for partial glass. This is a short, order-dependent GPU measurement, not end-to-end playback or a 60 fps guarantee. The experimental player built successfully; visible playback was not tested in the locked session.

`evidence/mac_175_glass_640.png` retains the new frame. Compared with the retained Windows raster and the immediately preceding Mac parcel frame, whole-image RGB MAE/RMSE in 8-bit sRGB codes changed from 31.006/45.510 to 28.675/41.354. The rectangle bounding changed pixels changed from 40.126/54.781 to 36.090/48.744. This is one comparison frame, with capture provenance and limitations in `../mac-film-sanctuary/README.md`; it is not evidence of full-film parity. Reproduce with:

```
swift platform/mac-film-orchid-glass/compare.swift \
  platform/mac-film-sanctuary/evidence/windows_175_raster_640.png \
  platform/mac-film-parcel/evidence/mac_175_parcel_640.png \
  platform/mac-film-orchid-glass/evidence/mac_175_glass_640.png
```
