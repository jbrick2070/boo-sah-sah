# Main orchid motion comparison

These 640×360 images are experimental offscreen graph renders with codec off,
partial glass enabled, and the source-derived night-sky route. The after images
use the main-orchid pose and the source-derived planter poses. The immediately
preceding graph images with an unposed main orchid are retained at
`../../../mac-film-orchid-glass/evidence/extended/mac-105-glass.png` and
`../../../mac-film-orchid-glass/evidence/extended/mac-196-glass.png`. The
Windows references are `../../../mac-film-integration/evidence/windows_105_raster_640.png`
and `../../../mac-film-sanctuary/evidence/wall-route/windows-196.png`; their
capture provenance and limits are documented alongside those files.

The output comes from `BOO_CAPTURE_ORCHID=1 bash platform/mac-film-integration/verify.sh /tmp/boo-hero-graph-after.png`.
Against the Windows raster captures, whole-frame 8-bit sRGB RGB MAE changed
from 69.460 to 69.153 at 105 seconds and from 21.298 to 21.176 at 196 seconds.
These are small changes in two unmatched offscreen images, not proof of film
parity; lighting, materials, geometry, camera inputs and presentation may differ.

Reproduce using `xcrun swift platform/mac-film-orchid-glass/compare.swift` with
the Windows reference, previous Mac image, and new Mac image as arguments.
