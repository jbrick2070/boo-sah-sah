# Mac asset verification

Run `bash platform/mac-assets/verify.sh` from the repository. The verifier uses
the original BMESH and BTEX loaders to validate every mesh and texture in the
asset directories, then creates matching Metal texture arrays and checks the
uploaded and read-back bytes for every slice and mip. It also runs a Metal
compute shader to read one texel per city-room atlas slice and mip, comparing
those results to the uncompressed source. It requires Xcode's command line
tools and a Metal device supporting the assets' pixel formats.

This checks loading, integrity, format mapping, texture storage and a limited
uncompressed shader-read path. It does not establish compressed texture image
quality, scene parity, or a clean texture-sharing output. Those require
separate GPU rendering and output tests.
