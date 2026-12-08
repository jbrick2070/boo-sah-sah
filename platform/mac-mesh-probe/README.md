# Metal original-mesh probe

Run `bash platform/mac-mesh-probe/run.sh /tmp/boo-orchid.png` to load the
original Glass Orchid BMESH using the upstream CRC- and bounds-validating loader,
draw its triangles with Metal using the authored full-film camera at 48 seconds,
and save an offscreen image. The probe also renders the same instant twice and
72 seconds once, checking deterministic pixels, visible geometry and a changed
view. The build is temporary and removed on exit.

The probe uses the original static orchid kit placement at these times and a
simple diagnostic normal-lit material. It does not implement the original
materials, lighting, animations, surrounding scene, or full-film playback; it
is not a parity or image-quality benchmark. Its reported GPU time is for this
single offscreen diagnostic draw only.
