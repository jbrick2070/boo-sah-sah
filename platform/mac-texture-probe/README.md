# Cross-process Metal texture probe

Run `bash platform/mac-texture-probe/run.sh` on macOS with Xcode's Metal
toolchain. The script builds in a temporary directory and removes it on exit.

The producer creates a non-global RGBA8 IOSurface and writes three different
640×360 frames with a Metal compute shader. It passes the surface's Mach send
right privately to a newly spawned receiver using registered Mach ports. The
receiver recreates the IOSurface and binds it to its own Metal texture, runs a
GPU read kernel, and checks every pixel of every frame against the expected
pattern. The producer waits for its GPU command buffer to finish before a pipe
signals the receiver; the receiver waits for its GPU read and pixel comparison
before acknowledging the next frame. The probe restores the producer's saved
registered ports immediately after the spawn.

On the M6 this passed for all 691,200 pixels across the three frames. The test
checks a private, synchronized, two-process GPU texture handoff. It does not
integrate a film frame, define a public consumer protocol, test a third-party
app, establish continuous streaming performance or color fidelity for HDR, or
implement the clean output feature in the film. Pipe barriers and synchronous
command-buffer waits are deliberately diagnostic, not a streaming design.

Apple documents [IOSurface-backed Metal textures](https://developer.apple.com/documentation/metal/mtldevice/maketexture%28descriptor%3Aiosurface%3Aplane%3A%29),
[creating a Mach right for an IOSurface](https://developer.apple.com/documentation/iosurface/iosurfacecreatemachport%28_%3A%29),
and [recreating an IOSurface from that right](https://developer.apple.com/documentation/iosurface/iosurfacelookupfrommachport%28_%3A%29).
The child inherits the registered right through the public `mach_ports_register`
and `mach_ports_lookup` APIs declared in the macOS SDK's Mach headers.
