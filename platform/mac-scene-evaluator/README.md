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
asset directory without changing them. It runs the shared original
`appendCityModules` conversion on Shenzhen and Taipei in the Windows order,
retaining the resulting module meshes, placements and lamp sources in
`Catalog::cityModules()`. For the recognized Taipei CRC it replaces the two
legacy ground submeshes with the surveyed basin mesh, and extracts the damper
into its own source-derived part 178 before emitting the processed Taipei kit.
A missing or invalid basin preserves the old ground and reports the reason via
`basinDiagnostic()`. The processed Taipei index buffer intentionally retains
unused slots left by the original damper split; packet ranges, not whole-buffer
coverage, determine which triangles are drawn. `evaluate` accepts the existing shared
`FrameContext` and `M1CameraState`, selects the original asset submeshes, and
emits ordered packets containing the source mesh/submesh and index range,
material and part IDs, actor ID, cutout and glass-candidate flags, and an
optional row-major world transform. The main orchid includes its two source
planter instances where the original film calls for them. The existing shared
`shanghaiRiverSample` and `isOrbitalCutaway` functions supply insert selection;
river scene time is retained separately from film time. The exact original
Windows activation body, city chunking and selection, `poseOrchid`, damper split and the iris/damper
setup/pivot blocks are extracted to `SourceRules.inc` from `src/render/trilogy_renderer.cpp`: the
source file remains canonical. The iris blocks use a narrow portable wrapper;
the separate test reference compiles the complete Windows transform method.
`extract-source.py --check` fails if that source changes. After reviewing a
source change, `--write` regenerates the extracted file. A future refactor
should move these rules into one shared source compiled by both renderers and
verify Windows regressions, rather than maintain a generated copy indefinitely.

Packet transforms are presently resolved only for original Shanghai part IDs
below 76; Shenzhen IDs below 20 and 100–125; Taipei IDs 0–8 and the split
damper (178); the main and
planter orchids; cathedral IDs 200–219; microbial IDs 220–227; and dawn IDs
230–249. The source-derived orchid pose honors the supplied reveal, motion,
edition and quality. The four iris-vane transforms use the original
`assets/physics/iris_mechanism.bphys`, shared `BakedTrack::sample` interpolation,
and the supplied finite `FrameContext.moodIrisAngle`, including the source's
clamp. `Catalog::load` retains an immutable copy of the mechanism; rebuild the
catalog after asset changes. The split damper similarly uses the original
`assets/physics/taipei_damper.bphys` and the source's time- and motion-dependent
pivot transform. Missing or invalid damper data is reported by
`damperDiagnostic()` and active packets carry `DamperMechanismUnavailable`.
This evaluator is not connected to the live director or renderer.

Other active parts remain packets with `world` empty and an explicit
`TransformIssue`. Missing, corrupt, incomplete or non-finite iris mechanism
data produces `IrisMechanismUnavailable` on active vane packets and retains the
specific reason in `Catalog::irisDiagnostic()` and the active evaluation's
`irisDiagnostic`. A consumer must not invent an identity transform or omit a
failed part silently. The original Windows renderer has an old-lean iris fallback and a static damper
fallback when baked data is absent; this proof deliberately reports unresolved
geometry instead of claiming those fallbacks are implemented. Non-finite director inputs
fail evaluation and clear its output.

`adjacentBatches` is a conservative, order-preserving list of **candidates**:
only consecutive instances of the exact same original submesh, with resolved
transforms and matching material-class flags, are combined. It is not the
Windows draw-batching implementation or a GPU command list. Glass is marked
as a *candidate*, since actual pass routing also depends on ray mode, AOV,
visibility, frustum and snapshot availability. City placement selection uses the original Windows chunk grouping, frustum,
LOD and detail-fade rules, extracted from the canonical source. The catalog
caches chunks and per-submesh detail anchors. `EvaluationOptions::aspect`
defaults to 16:9; `traceCity` requests the source's additional off-screen
ray-only candidates and defaults to false. A consumer must supply the actual
aspect and its own ray-mode decision. Invalid camera axes or aspect fail and
clear the evaluation. River and orbital inserts emit no generated city.

`cityPackets` are separate from the authored `packets` to preserve the existing
API's source order. They follow the Windows city loop order: module, submesh,
visible instances, then ray-only instances. Each identifies the original
module, placement, local index range, material, seed, source and shader part
(including its LOD flag), and final faded world transform. `cityBatches` group
only adjacent compatible packets and are candidates, not GPU commands. A
ray-only packet identifies a candidate caster; it is not evidence of ray
tracing, shadows, or actual rendering. This path includes generated building
modules, not generated lamps or media façades.

Every output sets `complete` false. Horizon, aircraft, vessels, birds, loose
petals, cloth, particles, media façades, lamp geometry and other
generated/deforming geometry, other baked mechanisms, material evaluation,
lighting, general culling/LOD, motion history, and final opaque/glass/ray
routing remain incomplete. Successful evaluation is **not** a complete scene or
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
against iris packets over six times and seven director inputs and against 54
damper poses spanning time, motion and reduced-flash settings. All iris
poses are also checked against the Mac fallback renderer's transform. An independent
preparation run uses the original city generator and a separately extracted
damper split to compare all compacted vertices, indices, submesh ranges,
modules, placements and lamp records. Every prepared draw range and its vertex
material/part tags is checked. The separately maintained Mac city adapter is
then compared across 84 cue, aspect and trace combinations, including exact
packet order, visible and ray-only placement selection, source material and
seed, LOD flags, ranges, transforms, and candidate batch coverage. Missing,
corrupt, incomplete and non-finite baked data, a non-finite director input,
and a seek away and back are tested. Missing/corrupt basin and
missing/corrupt/incomplete/non-finite damper cases are also checked. The city adapter is a separate implementation of the same source rules; other
references include extracted Windows logic. These checks test extraction and
packet plumbing; they are not an independent validation of the Windows
source's intended behavior or a Windows executable comparison.

On the M6, the test passed 35 cue cases and 4,372 ordered source packets, 1,094
existing-adapter transform comparisons, 1,716 Windows-source orchid-pose
comparisons, 672 live iris-transform comparisons against both the original
Windows and Mac fallback transforms, and 506 safe adjacent instance merges.
The maximum iris error was zero in both comparisons.
The original city preparation produced 156 modules, 4,984 placements and
649 lamp records. The city adapter comparison covered 253,281 ordered packets,
including 72,493 ray-only packets, with zero maximum matrix error. The
source-matching damper split produced 50,176 triangles
and the basin contains 43,200 triangles. With valid mechanisms, those sampled
assets have zero unresolved transforms; missing or invalid mechanism fixtures
retain explicit unresolved packets and diagnostics. The tests use temporary build files,
removed on exit. No rendered image, complete
film playback, scene-wide material/ray parity or frame-time claim follows from
this proof.
