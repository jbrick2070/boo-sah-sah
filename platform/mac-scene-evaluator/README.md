# Portable source-scene packet proof

This isolated C++ component is a starting point for sharing the film's scene
selection and draw data with a future Metal backend. It has **no Metal, AppKit,
Direct3D or Windows API dependency**, does not edit the Windows renderer, and is
not connected to the player. `ScenePackets.hpp` is a C++ interface, not a stable
C ABI or a shader-uniform layout. The first proof reuses the pure-C++
cathedral and Shenzhen transform helpers currently located under
`platform/mac-film-mesh`; those paths are a temporary dependency and should
move to the shared renderer layer when Windows adopts the same evaluator.

`Catalog::load` reads the seven original CRC-checked BMESH files from the given
asset directory without changing them. `evaluate` accepts the existing shared
`FrameContext` and `M1CameraState`, selects the original asset submeshes, and
emits ordered packets containing the source mesh/submesh and index range,
material and part IDs, actor ID, cutout and glass-candidate flags, and an
optional row-major world transform. The main orchid includes its two source
planter instances where the original film calls for them. The existing shared
`shanghaiRiverSample` and `isOrbitalCutaway` functions supply insert selection;
river scene time is retained separately from film time. The exact original
Windows activation body, `poseOrchid` body and the iris setup/pivot blocks are
extracted to `SourceRules.inc` from `src/render/trilogy_renderer.cpp`: the
source file remains canonical. The iris blocks use a narrow portable wrapper;
the separate test reference compiles the complete Windows transform method.
`extract-source.py --check` fails if that source changes. After reviewing a
source change, `--write` regenerates the extracted file. A future refactor
should move these rules into one shared source compiled by both renderers and
verify Windows regressions, rather than maintain a generated copy indefinitely.

Packet transforms are presently resolved only for original Shanghai part IDs
below 76; Shenzhen IDs below 20 and 100–125; Taipei IDs 0–8; the main and
planter orchids; cathedral IDs 200–219; microbial IDs 220–227; and dawn IDs
230–249. The source-derived orchid pose honors the supplied reveal, motion,
edition and quality. The four iris-vane transforms use the original
`assets/physics/iris_mechanism.bphys`, shared `BakedTrack::sample` interpolation,
and the supplied finite `FrameContext.moodIrisAngle`, including the source's
clamp. `Catalog::load` retains an immutable copy of the mechanism; rebuild the
catalog after asset changes. This evaluator is not connected to the live
director or renderer.

Other active parts remain packets with `world` empty and an explicit
`TransformIssue`. Missing, corrupt, incomplete or non-finite iris mechanism
data produces `IrisMechanismUnavailable` on active vane packets and retains the
specific reason in `Catalog::irisDiagnostic()` and the active evaluation's
`irisDiagnostic`. A consumer must not invent an identity transform or omit a
failed part silently. The original Windows renderer has an old-lean fallback
when baked data is absent; this proof deliberately reports unresolved geometry
instead of claiming that fallback is implemented. Non-finite director inputs
fail evaluation and clear its output.

`adjacentBatches` is a conservative, order-preserving list of **candidates**:
only consecutive instances of the exact same original submesh, with resolved
transforms and matching material-class flags, are combined. It is not the
Windows draw-batching implementation or a GPU command list. Glass is marked
as a *candidate*, since actual pass routing also depends on ray mode, AOV,
visibility, frustum and snapshot availability. Every output sets `complete`
false: this raw-asset proof omits the Taipei basin replacement and damper
split; procedural city modules, horizon, aircraft, vessels, birds, loose petals,
cloth, particles and other generated/deforming geometry; other baked mechanisms;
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
orchid pose is checked across motion, Family/Midnight and quality variations.
The complete Windows transform method is separately extracted and compared
against iris packets over six times and seven director inputs; neutral-iris
results are also checked against the existing Mac raster adapter. Missing,
corrupt, incomplete and non-finite baked data, a non-finite director input,
and a seek away and back are tested. Since the reference is the same extracted Windows logic, this tests
extraction and packet plumbing; it is not an independent validation of the
Windows source's intended behavior or a Windows executable comparison.

On the M6, the test passed 35 cue cases and 4,372 ordered source packets, 1,094
existing-adapter transform comparisons, 1,716 Windows-source orchid-pose
comparisons, 672 complete Windows-source iris-transform comparisons (maximum
error 0), 96 neutral Mac iris comparisons and 506 safe adjacent instance merges.
With the original mechanism present, those sampled raw assets have zero
unresolved transforms; missing or invalid mechanism fixtures retain explicit
unresolved packets and diagnostics. The tests use temporary build files,
removed on exit. No rendered image, complete
film playback, scene-wide material/ray parity or frame-time claim follows from
this proof.
