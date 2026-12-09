# Portable source-scene packet proof

This isolated C++ component is a starting point for sharing the film's scene
selection and draw data with a future Metal backend. It has **no Metal, AppKit,
Direct3D or Windows API dependency**, does not edit the Windows renderer, and is
not connected to the player. `ScenePackets.hpp` is a C++ interface, not a stable
C ABI or a shader-uniform layout.

`Catalog::load` reads the seven original CRC-checked BMESH files from the given
asset directory without changing them. `evaluate` accepts the existing shared
`FrameContext` and `M1CameraState`, selects the original asset submeshes, and
emits ordered packets containing the source mesh/submesh and index range,
material and part IDs, actor ID, cutout and glass-candidate flags, and an
optional row-major world transform. The main orchid includes its two source
planter instances where the original film calls for them. The existing shared
`shanghaiRiverSample` and `isOrbitalCutaway` functions supply insert selection;
river scene time is retained separately from film time. The exact original
Windows activation body and `poseOrchid` body are extracted to `SourceRules.inc`
from `src/render/trilogy_renderer.cpp`: the source file remains canonical.
`extract-source.py --check` fails if that source changes. After reviewing a
source change, `--write` regenerates the extracted file. A future refactor
should move these rules into one shared source compiled by both renderers and
verify Windows regressions, rather than maintain a generated copy indefinitely.

Packet transforms are presently resolved only for original Shanghai part IDs
below 76; Shenzhen IDs below 20 and 100–125; Taipei IDs 0–8; the main and
planter orchids; cathedral IDs 200–219; microbial IDs 224–227; and dawn IDs
230–249. The source-derived orchid pose honors the supplied reveal, motion,
edition and quality. Other active parts are preserved as packets with `world`
empty and counted in `unresolvedTransforms`; a consumer must not treat them as
identity transforms or silently omit them. The sampled original inventory's
unresolved parts are the four microbial iris vanes (kit 5, parts 220–223),
which require director state and baked mechanism handling.

`adjacentBatches` is a conservative, order-preserving list of **candidates**:
only consecutive instances of the exact same original submesh, with resolved
transforms and matching material-class flags, are combined. It is not the
Windows draw-batching implementation or a GPU command list. Glass is marked
as a *candidate*, since actual pass routing also depends on ray mode, AOV,
visibility, frustum and snapshot availability. Every output sets `complete`
false: this raw-asset proof omits the Taipei basin replacement and damper
split; procedural city modules, horizon, aircraft, vessels, birds, loose petals,
cloth, particles and other generated/deforming geometry; baked mechanisms;
material evaluation; lighting; culling/LOD; motion history; and final
opaque/glass/ray routing. Successful evaluation is **not** a complete scene or
permission to render missing pieces as if they existed.

Run `bash platform/mac-scene-evaluator/verify.sh` on the Mac. The test compiles
the Windows selection method again as a separately extracted reference and
checks all 250 part IDs across seven kits at 35 exact cue/sample points (61,250
comparisons). It also compares the ordered packets and source ranges for every
raw asset submesh to that reference, exercises river and orbital overrides,
interactive and AOV exclusions, invalid-input clearing, cutout/glass flags,
and conservative batch continuity. A separately compiled copy of the Windows
orchid pose is checked across motion, Family/Midnight and quality variations;
other supported transforms are compared with the existing isolated raster
adapters. Since the reference is the same extracted Windows logic, this tests
extraction and packet plumbing; it is not an independent validation of the
Windows source's intended behavior or a Windows executable comparison.

On the M6, the test passed 35 cue cases and 4,372 ordered source packets, 1,094
existing-adapter transform comparisons, 1,716 Windows-source orchid-pose
comparisons and 506 safe adjacent instance merges. Across those cases it
reported 144 unresolved packet instances for the four iris-vane part IDs. The
tests use temporary build files, removed on exit. No rendered image, complete
film playback, scene-wide material/ray parity or frame-time claim follows from
this proof.
