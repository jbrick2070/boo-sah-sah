# Experimental film graph to Syphon client

This is a headless, cross-process functional probe. It builds the pinned official
Syphon framework in a temporary directory, renders the existing experimental
film graph at 48, 86, 175 and 350 seconds, and publishes its 640×360 BGRA8 canvas to
an independent client using the official `SyphonMetalServer` and
`SyphonMetalClient` through the same bounded `FilmSyphonOutput` controller used
by the experimental player. For each frame the client compares all 921,600 bytes of its
GPU read to a producer-side reference captured before a synthetic UI marker
and, at 175 seconds, the codec-view shader fallback. The other three frames use
codec-off mode. When repeating frames for client discovery, the fixture uses a
saved clean texture so the marker cannot contaminate the repetition. On this M6 the four frames matched all
3,686,400 bytes; the fixture also verified that its final display output differed
from the clean canvas and contained the synthetic marker.

Set `BOO_SYPHON_GRAPH_RESOLUTION=1440` to render and read back the same
four samples at native 2560 × 1440. On 9 December the M6 client matched
all 14,745,600 BGRA bytes in each frame, including the codec-view test at
175 seconds and the backward seek to 86 seconds. The sandbox matrix still
found a sender initialization failure under App Sandbox.
[Sandbox evidence](../mac-syphon-sandbox/evidence.txt)

Run `./platform/mac-syphon-graph/verify.sh` from the repository root. It requires
Xcode, the Metal toolchain and network access to fetch official Syphon commit
`f4761677a45b8034a3c2069ec0f3d2553da81fba`. The SDK build, temporary raw
frame references, client and server are removed when the script exits. The
framework is never installed system-wide. The unique server name is published
to the local Syphon directory during the test; its IOSurface sharing is
discoverable, unlike the private XPC transport in `../mac-clean-output`.

The graph is the **incomplete experimental renderer**, not proof that the full
film image is correct. The test marker is synthetic rather than the actual
AppKit interface, and this uses a codec shader fallback, not a hardware codec
round trip. This probe exercises the player's publication controller in a
headless harness but does not verify the actual player window, OBS
or another third-party receiver, establish sustained throughput or frame time,
cover real playback and seek behavior, test dynamic resizing, prove HDR output,
or make a signed distribution. The controller bounds in-flight submissions and
handles enable/disable and seek retirement, but its real-player behavior and
release packaging are not established. See `../mac-syphon-probe/README.md` for further Syphon constraints
and `../mac-clean-output/README.md` for the distinct private XPC transport.
