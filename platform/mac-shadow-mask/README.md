# Reusable Metal film shadow mask

`FilmShadowMask` is an experimental Metal component that converts the current
film mesh renderer's **linear camera-to-surface distance** into a directional
visibility mask. It accepts an authoritative snapshot of world-space indexed
triangles, builds a Metal primitive acceleration structure, reconstructs world
positions from the distance texture and film camera, and writes R32Float:
`0` for blocked and `1` for visible or background. Far, zero, negative, and
nonfinite depth produce a neutral `1`. The light must be normalized and a
positive world-space ray bias is required. Invalid dimensions, texture usage,
or aliased input/output textures are rejected.

Run `bash platform/mac-shadow-mask/verify.sh /tmp/boo-shadow-mask.png` to test
against the actual `FilmMeshRenderer` depth MRT at the authored 48-second
camera. Omit the path to remove the image with the temporary build. The test
uses the posed hero and two moving planters plus active cathedral parts at 48s
(169,492 triangles in the latest run). It compares 96 distributed background, lit,
and shadow pixels with an independent CPU triangle intersector; for the 64
surface samples it also compares reconstructed primary hit distance to the
actual raster output. It tests invalid depth and rejected inputs.

On the M6, the current 48-second snapshot passed all 96 stratified checks,
with maximum reconstructed-distance error 0.0001011 scene units. Of 57,600
pixels, 21,851 were background, 25,060 lit and 10,689 shadowed. This is one
sampled scene and does not establish playback performance or animated-scene
coverage.

## Integration needed

The component is not wired into the experimental film renderer. Its input
geometry is a snapshot; animated, moved, or hidden objects need the exact same
visibility and transforms as the raster pass and a rebuilt or refitted
acceleration structure before use. The test deliberately covers only one 48-second orchid and cathedral snapshot; city geometry and animated parts
must be supplied and validated before a broader scene claim. The current depth
buffer can include the procedural background, while this snapshot cannot
occlude with that background's geometry. The mask's fixed bias and one hard
directional ray do not provide soft shadows, denoising, or alpha handling.

Do not multiply the existing combined HDR frame by this mask: the mesh material
currently combines ambient and direct contributions, so that would darken
ambient/emissive light incorrectly. A film integration needs a matching depth
prepass or G-buffer, this visibility pass, and material shading that applies the
mask only to the corresponding direct light. Geometry sharing, temporal changes,
other acts, image comparisons, full-resolution frame time, and fallback on
unsupported devices remain to be verified. Apple documents the underlying
[Metal acceleration structures](https://developer.apple.com/documentation/metal/ray-tracing-with-acceleration-structures).
