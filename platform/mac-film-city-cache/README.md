# Cached and asynchronous city preparation proof

This isolated CPU module prepares the existing source-derived city packets for
a future renderer. It is **not connected to the player or film graph**. It
caches the flattened building geometry, indices and submesh lookup once, then
prepares only the changing selected instances and batches per frame. A bounded
worker can run the source scene evaluator and that dynamic preparation away from
the rendering thread. The current player still uses the old per-frame packer.
No frame-rate or latency claim follows from this proof.

`Geometry::create` retains an immutable scene catalog and validates/rebases its
module geometry into one stable set of arrays. For the current assets this is
34,866 vertices, 50,796 indices and 594 submeshes: 2,436,984 bytes (about
2.32 MiB) of array payload in addition to the retained catalog, allocator
overhead and any future GPU buffers. A renderer could upload these arrays once
and retain them while that catalog is valid. A new catalog needs a new cache.
`Geometry::prepare` consumes the existing evaluator's city packets and emits
only changing 112-byte shader instances and adjacent batches. It preserves
source order, world/inverse transforms, material, seed and LOD flags. Its stable
mesh IDs differ from the old per-frame IDs but refer to identical source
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

This freshness rule can discard work during continuous playback. If preparation
is slower than submissions, the fallback may remain active indefinitely; no
prediction, deadline, cache warming, thread priority, cancellation of a running
job, GPU buffer lifetime or measured playback policy is implemented. The worker
currently evaluates the whole shared scene before extracting city packets and
still performs the time-dependent selection, transforms and instance packing
for each accepted job. Existing scene inputs with caller-owned pointers need a
safe ownership design before this path can support them. It also does not build
ray-tracing structures or port missing glass, cutouts, city lights or particles.

Run from the repository root:

```sh
bash platform/mac-film-city-cache/verify.sh
bash platform/mac-film-city-cache/verify-gpu.sh <verified-shader-batch-build>
```

The CPU test compares against the previously verified packer across 102
cue/aspect/ray combinations and 203,266 visible instances. It checks every
referenced vertex/index, world and inverse transform, material, seed, LOD flag
and batch, plus invalid LOD and singular failure clearing. It verifies retained
catalog lifetime; distinct camera/seek/trace requests; bad-time and borrowed
pointer, camera and aspect fallback; 120 rapid and 80 concurrent submissions; exact latest-token
publication; and worker destruction with a request in flight. These checks
exercise the implementation but are not a formal race-freedom proof.

The GPU test adapts the existing source-shader fixture to consume cached arrays
and compares raw RGB and distance byte for byte with the previous packer, at
Taipei 30s, Shenzhen 250s and dawn 350s. All three matched on this M6. The
fixture copies the cached arrays into its diagnostic wrapper; it does not prove
an upload-once graph implementation. The earlier city fixture's limited wired
D3D comparisons and their edge differences are documented in
[the original city module](../mac-film-original-city/README.md). No new Windows
regression, complete scene, visual-quality or sustained-performance claim follows.
