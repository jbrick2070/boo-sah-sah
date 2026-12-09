# Syphon Metal interoperability probe

This is an isolated feasibility check, **not a film-player integration or a release feature**. It builds the official [Syphon framework](https://github.com/Syphon/Syphon-Framework) from pinned commit `f4761677a45b8034a3c2069ec0f3d2553da81fba` into a temporary directory, creates separate command-line Metal server and client processes, discovers the server through the Syphon directory, and compares every byte of a synthetic 64 × 36 BGRA frame read by the receiver. It checks that each process's registered Mach-port names are unchanged across its lifecycle. The temporary checkout, framework and executables are removed on exit; nothing is installed in a system-wide framework directory or taken from the user's OBS installation.

Run from the repository root with Xcode, its Metal toolchain, and internet access:

```sh
./platform/mac-syphon-probe/verify.sh
```

On this M6 mini, the framework built with Xcode 27.2; the independent Metal client discovered the publisher and matched all 9,216 bytes. Both processes' registered-port snapshots matched. This does not establish behavior with the film graph, multiple frames or receivers, dynamic resize, seek, backpressure, crashes, app sandboxing, color management, OBS, end-user distribution or sustained frame time. The test uses a shared Metal test texture and synchronously reads a tiny image; it makes no performance claim.

A distributable player could build the pinned framework from its official source and embed/sign it inside the app, including the required upstream license notices. That packaging, release signing and integration have not been implemented or verified. Check the source and license at the pinned revision when updating the dependency. Syphon's published source uses discoverable `IOSurface` IDs and `IOSurfaceLookup`; its frames are therefore not the private XPC surfaces used by `platform/mac-clean-output`. Any future user-facing option should make that sharing behavior clear. BGRA8 is the upstream server's current surface format, so this probe does not establish an HDR texture path.
