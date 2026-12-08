# Incremental film mesh renderer

`FilmMeshRenderer` is a reusable Metal render-encoder component for the original
Glass Orchid BMESH and its original BC7 sRGB albedo, BC5 tangent-space normal,
and BC7 linear ORMT arrays. It uses the original
full-film camera and the authored static orchid kit placement, including the
late-film keepsake scale/position and the Shenzhen-act omission. It accepts an
existing render encoder, so a later film renderer can compose it with other
geometry. The host must supply a `.depth32Float` depth attachment and a Metal
library containing `FilmMesh.metal`.

An optional scene-occlusion mode also reads an existing linear ray-distance
texture and writes surviving mesh distances to a second color attachment. The
isolated `platform/mac-film-integration` graph exercises that mode before bloom
and compositing; see its README for the important limitations.

Run `bash platform/mac-film-mesh/verify.sh /tmp/boo-film-mesh.png`. This loads
the original assets through their CRC-validating loaders, compares texture-on
and texture-off Metal renders, checks camera movement and deterministic repeat,
and confirms that the orchid is omitted in the Shenzhen act. It compares GPU
normal reconstruction and isotropic GGX with independent CPU reference values,
and compares two sampled texels per slice and mip of the BC5 normal array with
an independent CPU BC5 decoder. It also checks that independently disabling
normal and ORMT maps changes the rendered image. Its temporary build is deleted
on exit. It requires BC texture compression support.

This is one static object with the original isotropic direct-GGX body and a
diagnostic light. It does not yet implement the full original material model,
IBL, clearcoat, multi-scattering, transparency, petal animations, city
instances, or RT. Normal-map samples are checked against a CPU decoder; BC7
sample/color parity and full image quality against Windows remain unverified.
It is not a completed film renderer or evidence of image parity. Its GPU timing
is only for this diagnostic draw.
