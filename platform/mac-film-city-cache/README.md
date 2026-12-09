# Cached and asynchronous city preparation proof

This module prepares existing source-derived city packets. An experimental
exact-token path is connected to the opt-in original-city film graph with
`BOO_ORIGINAL_CITY_CACHE=1` and `BOO_ORIGINAL_CITY=1`. It
caches the flattened building geometry, indices and submesh lookup once, then
prepares only the changing selected instances and batches per frame. A bounded
worker can run the source scene evaluator and that dynamic preparation away from
the rendering thread. The existing per-frame packer remains the fallback whenever exact preparation is pending, seeking, invalid, or unavailable.
No frame-rate or latency claim follows from this proof.

`Geometry::create` retains an immutable scene catalog and validates/rebases its
module geometry into one stable set of arrays. For the current assets this is
34,866 vertices, 50,796 indices and 594 submeshes: 2,436,984 bytes (about
2.32 MiB) of array payload in addition to the retained catalog, allocator
overhead and any future GPU buffers. A renderer could upload these arrays once
and retain them while that catalog is valid. A new catalog needs a new cache.
`Geometry::prepare` consumes the existing evaluator's city packets and emits
only changing 112-byte shader instances and adjacent batches. It preserves
source order, world/inverse transforms, material, seed and LOD flags. Each dynamic frame also retains a 12-byte source
identity per instance (plus vector allocation overhead) for recent-frame
verification. Its stable mesh IDs differ from the old per-frame IDs but refer to identical source
vertices and indices. Ray-only, glass and cutout packets stay excluded and are
counted for fallback; invalid ranges, mismatched source metadata or singular
transforms clear the output and return an error.

`Worker` retains the cache and copies each accepted frame, camera and options
into an owned job. It rejects a frame containing either caller-owned pointer,
rather than access that memory after its lifetime. At most one job runs and one
latest job waits; submitting again replaces any waiting job. Every attempted
submission gets a unique increasing token, even when its inputs are rejected.
Results are published only for the latest token. `poll` distinguishes `Ready`,
`Pending`, `Failed`, `Superseded` and `Invalid`; pending and failure require the
existing city fallback, never the last available scene. A seek, camera change,
resize, option change or new sample must submit a new request. Callers must keep the input values stable
while `submit` copies them. The renderer must serialize its submit/poll/encode decisions on its owning thread, check the
latest token immediately before use, and discard any previously retained
`Ready` result after a new submission. The worker cannot revoke an already
returned shared pointer. Destruction joins the worker and may wait for its
current CPU job.

This exact-token freshness rule can discard work during continuous playback. If
preparation is slower than submissions, the fallback may remain active
indefinitely. The worker
currently evaluates the whole shared scene before extracting city packets and
still performs the time-dependent selection, transforms and instance packing
for each accepted job. Existing scene inputs with caller-owned pointers need a
safe ownership design before this path can support them. It also does not build
ray-tracing structures or port missing glass, cutouts, city lights or particles.

`MetalCityBuffers` is the GPU-lifetime bridge used by this experimental path. It uploads the immutable
geometry once per Metal device and cache, validates each frame's source IDs and
batch ranges, and copies changing instances into a fresh shared buffer. Each
lease owns its static and dynamic buffers, and its command completion handler
retains them even when the host uses an unretained-reference command buffer.
The host must pass the lease the render encoder belonging to that command, bind
the validated source shader pipeline, scene, textures and depth state first, and
keep the existing city available on any error. Dynamic buffers are not reused
across distinct frames. An empty valid frame draws nothing. GPU allocation and
per-frame instance-copy costs have not been measured.

`ExactCityController` is the owner-thread integration for
that bridge and the strict `Worker`. It reuses a prepared GPU lease only when
sample, camera, viewport, timeline and relevant source state remain identical;
changed input submits a new token and returns the existing fallback while work
is pending. A seek, missing timing, borrowed frame pointer or error also returns
fallback. Repeated identical frames can reuse the same immutable lease; ordinary
advancing playback can still fall back every frame. It does not use the recent
certificate or claim a 60 fps improvement. The entire frame input must remain
stable while `step` copies it, and changes to source city dependencies
require reviewing the exact-input comparison.

`RecentSchedule` and `RecentWorker` are a **separate experimental** strategy;
they leave the strict `Worker` unchanged. They can retain a completed job even
when newer ordinary frames have been submitted. They never expose that older
frame for rendering until a proof for the exact current request is supplied.
The default policy permits at most 1/30s of film-time age, 0.05 scene units of
camera-eye movement, 0.25° of camera-basis rotation and 0.0005 radians of FOV
change. A caller may tighten these bounds, but not loosen them. These are
experimental gates, not proven perceptual thresholds.

For an otherwise eligible older candidate, the scheduler returns `NeedsProof`.
The synchronous `prove` operation replays only the source city chunk, frustum,
LOD and detail-fade rules for the current request. It does not rebuild authored
mesh packets, city packet arrays or GPU instance buffers. The copied selector and
Taipei kit transform are generated from the canonical source; the generation
check also pins the shared evaluator's source so a changed selection or emitter
must be reviewed. Both the evaluator and certificate must be compiled with
`-ffp-contract=off` and without fast-math. Source drift, invalid numerical input,
unsupported detail tiers or uncertain data must fall back.

The certificate compares exact ordered module, submesh, placement, material,
seed, LOD and fallback classifications, and validates cached mesh references
and batch ranges. It computes a conservative L1 bound on source-vertex
position change from each module's checked axis-aligned bounds, widening each
non-negative floating-point step upward. A different selection or a bound above
0.05 scene units returns `Incompatible` and requires fallback. Frames retain and
identify the exact immutable geometry they index; a frame from a different cache
is rejected. The bound covers mathematical affine positions using the stored
float coefficients, not GPU arithmetic, pixel differences, finite inverse
changes, normal/lighting changes or all scene occlusion. It is not full visual
parity, and callers must treat cache-produced frames as immutable. The city-only
certificate by itself does not enforce the scheduler's age, camera or cue
gates; direct users must enforce those separately.

Requests include the exact viewport and must provide a `sceneEpoch` for seeks,
resets or any external scene-state change and a `cueSerial` that changes at
every cue. The scheduler additionally invalidates on explicit seek, backward or
large timeline jumps, viewport, relevant state and known source cue boundaries.
The owner must propagate the actual camera used for rendering. A small forward
seek without a seek flag or changed epoch cannot be inferred reliably. The owner
must serialize submit/poll/encode, retain the fallback underneath and recheck the
latest token immediately before use. An already returned pointer cannot be
revoked. A proof is bound to both the current request and prepared candidate;
an old proof cannot authorize a newer frame or a replaced result.

The new mechanism prevents an older successful job from being discarded merely
because ordinary updates arrived while it ran. `RecentWorker` runs one preparation
job at a time; it does not create a separate proof thread or queue, so its owner
must schedule proof work on a separate non-render execution context. It does **not** guarantee useful
playback progress: `RecentWorker::prove` is synchronous and must run off the
render thread. It still evaluates the original city culling and LOD and checks
selected transforms. If either work or proof finishes after its token is
superseded, the fallback may still remain active indefinitely. The certificate
avoids the full-scene and packet reconstruction work structurally, but no elapsed
time improvement has been measured. No prediction, cancellation of a running
job, GPU upload/lifetime policy, real playback timing or 60 fps measurement has
been implemented.

Run from the repository root:

```sh
bash platform/mac-film-city-cache/verify.sh
bash platform/mac-film-city-cache/verify-gpu.sh <verified-shader-batch-build>
bash platform/mac-film-city-cache/verify-metal.sh
bash platform/mac-film-city-cache/verify-controller.sh
bash platform/mac-film-city-cache/verify-metal-pixels.sh <verified-shader-batch-build>
```

The CPU test compares against the previously verified packer across 102
cue/aspect/ray combinations and 203,266 visible instances. It checks every
referenced vertex/index, world and inverse transform, material, seed, LOD flag
and batch, plus invalid LOD and singular failure clearing. It verifies retained
catalog lifetime; distinct camera/seek/trace requests; bad-time and borrowed
pointer, camera and aspect fallback; 120 rapid and 80 concurrent submissions; exact latest-token
publication; and worker destruction with a request in flight. The additional
scheduler test simulates a completion delayed by two frame updates and permits
1/30s reuse only after proof. It tests rejected over-age, camera, FOV and world
motion; bad inputs and preparation failure; resize, seek, external cue/epoch and
16 source boundaries; stale proof; and the threaded wrapper. These checks are not
a formal race-freedom proof or an uncontended performance measurement.

The city-only certificate was compared to a separately compiled full-evaluator
oracle over 1,360 finite test cases. The grid includes both sides of actual LOD
and detail-omission thresholds (800 cases), left/right frustum planes (200),
16 cue boundaries, ray-only selection and interactive overrides. It observed
changed selections in 228 LOD-grid, 180 fade-grid and 112 frustum-grid cases.
The certificate made no unsafe pass and no extra conservative fallback against
the tested Euclidean oracle. This is exhaustive over that finite grid, not over
all possible floating-point inputs or a formal machine-checked proof.

A real source-selection edge was found at Taipei 30s: translating the camera
only −0.020 scene units introduced one new city packet. The proof rejected the
older candidate. With the camera held constant and time advanced by 1/60s, five
of seven sampled cues (30, 105, 175, 250 and 350s) passed, while 337 and 340s
fell back because the conservative dawn transform displacement exceeded the
limit. These are targeted correctness samples, not a film-wide visual-quality
study.

The Metal lifetime test staged two source frames, mutated and released their
CPU owners, then submitted two unretained-reference GPU commands in reverse
order. GPU readback matched 373,632 and 106,848 instance bytes and 2,231,424
static vertex bytes. It also checked static-buffer sharing, separate frame
buffers, invalid slots and metadata, empty frames and foreign geometry. The
exact controller test checked repeat reuse and fallback/invalidation for
sample, camera, viewport, timeline, seek, invalid timing and input. The lease
pixel test drew through the actual validated shader binding slots and matched
the original city fixture byte for byte at 30, 250 and 350 seconds. These are
offscreen functional checks, not onscreen presentation or performance tests.

The GPU test adapts the existing source-shader fixture to consume cached arrays
and compares raw RGB and distance byte for byte with the previous packer, at
Taipei 30s, Shenzhen 250s and dawn 350s. All three matched on this M6. The
fixture copies the cached arrays into its diagnostic wrapper; it does not prove
an upload-once graph implementation. The earlier city fixture's limited wired
D3D comparisons and their edge differences are documented in
[the original city module](../mac-film-original-city/README.md). No new Windows
regression, complete scene, visual-quality or sustained-performance claim follows.

The opt-in live film-graph check is run with
`BOO_TEST_ORIGINAL_LIVE_DIR=<verified shader build> bash platform/mac-film-integration/verify.sh`.
On the M6 it rendered 105s and 250s with validated live camera/scene snapshots;
exact-cache output and pending fallback both matched the uncached source-city
image byte for byte. Seeking and absent presentation timing selected fallback.
This check uses repeated identical samples, not continuous playback, and does not
establish a frame-rate improvement or full-film visual parity.
