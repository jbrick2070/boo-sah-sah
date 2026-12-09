# Experimental delivered parcel

The experimental Metal mesh pass generates the original `buildParcelHardware` case, winch line and dock (parts 173–175), uses the original `sanctuaryParcelPose` and `parcel_winch.bphys` track, and writes to the existing HDR and depth targets. Default full-motion playback is a pure function of film time. If the track is absent or does not cover a time, the original authored pose is used. The source kit-2 selection hides these parts during Shenzhen [245,275) and from 335.5 onward; the renderer also suppresses ordinary meshes for the Shanghai insert and orbital cutaway. Scene option 2048 hides the parcel for diagnosis.

`bash platform/mac-film-mesh/verify.sh /tmp/parcel-mesh.png` checks timing boundaries, the baked case position, line-to-latch alignment, unbaked fallback and 175s on/off pixels. `bash platform/mac-film-integration/verify.sh /tmp/parcel-graph.png` tests the full graph and depth occlusion at selected times; the 175s output is `/tmp/parcel-graph.png.microbial.png`. `FILM_PLAYER_APP=/tmp/BooParcelTest.app bash platform/mac-film-player/build.sh` builds the experimental player. The player was not visibly exercised in this locked session.

The retained 640x360 Mac capture is `evidence/mac_175_parcel_640.png`; it is compared against the retained Windows raster capture and preceding Mac capture from `../mac-film-sanctuary/evidence/`. Run:

```
swift platform/mac-film-parcel/compare.swift \
  platform/mac-film-sanctuary/evidence/windows_175_raster_640.png \
  platform/mac-film-sanctuary/evidence/mac_175_after_640.png \
  platform/mac-film-parcel/evidence/mac_175_parcel_640.png
```

On this M6, at the single 175s frame, whole-image RGB MAE/RMSE in 8-bit sRGB codes changed from 32.861/48.134 to 31.006/45.510. The selected case-and-dock rectangle changed from 49.860/68.777 to 22.738/33.321. The mesh-only on/off test changed 8,650 pixels. The integration graph verified that a near depth surface hides all mesh fragments at 175s and far depth exposes 205,393. This is one image comparison, not full-film parity; the provenance and limitations of the Windows capture are documented in `../mac-film-sanctuary/README.md`.

The case uses the existing partial Metal material shader and original texture arrays; specialized Windows parcel finish, emissive treatment, shadows/reflections and full material lighting remain unported. The courier aircraft is not yet drawn here. The experimental player has only the default motion setting; reduced-motion scaling of the baked sway remains unimplemented. Other scene geometry, director-driven appearance and film-wide comparisons remain incomplete. Parcel geometry is not part of the separate partial ray-shadow acceleration structure.
