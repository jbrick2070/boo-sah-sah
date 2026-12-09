# Orchid investigation evidence

The two Mac 95-second PNGs were captured at 640×360 with the same experimental
graph before the night-sky route was extended. The only difference between them
is the film-only suppression of the old Taipei shader's procedural flower. The
bright extra flower above the authored mesh is visible before and absent after.
The procedural stem and other background geometry were not removed in that test.
The current graph uses the source-derived sky at 95s, so its surrounding scene
differs from both images. The authored mesh has incomplete deformation, glass,
material and lighting work.

The Windows 105-second image was captured on 2026-12-08 from the existing
`D:\boo-sah-sah\mac-port-regression-20261208\Release\boo_integration_tests.exe`
using `--film-captures --film-capture-seconds 105 --no-activate`. The test
reported native 1440p, repeated-frame and clean-feed checks passed. The original
full-size PNG SHA-256 was
`fdd54b11d4cccb720a7b6f7325fc62927fb951d8df17448fde19475ff5c9288a`;
this retained copy was downsampled to 640×360. The capture and transfer used the
active Windows PC on the wired `10.55.0.x` link; SSH and SCP were bound to the
Mac's `10.55.0.2` with batch mode and strict host-key checking. The source tree
and binary provenance have not been independently re-established for this shot.

The Windows shot also deliberately crops the main flower at the top of frame.
Its petals are translucent, and it contains substantially different lighting
and surroundings from the current Mac graph. This comparison does not establish
visual parity or test the reported appearance in the user's playing session.
