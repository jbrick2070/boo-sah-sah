# Per-part sanctuary depth attribution at 2:34

The 640 × 360 sample at film frame 7,392,000 reproduced its own source-ray
packet D32 byte for byte. Of 52,778 source-covered pixels that failed the
strict ray depth test, 21,191 had exactly the depth of the independently
rendered microbial sanctuary. The part captures account for all of those
sanctuary matches.

| Fallback part | Pixels with matching nearer depth | Exactly one ULP nearer |
| --- | ---: | ---: |
| 220 | 1,409 | 1 |
| 221 | 64 | 0 |
| 222 | 132 | 0 |
| 223 | 253 | 0 |
| 224 | 6,568 | 226 |
| 225 | 4,307 | 21 |
| 226 | 4,162 | 313 |
| 227 | 4,296 | 234 |

Parts 220–223 are the four animated iris vanes. The fallback formerly used
a neutral iris angle even when the source raster and ray passes used the
live director angle. Parts 224–227 have fixed placements and account for
19,333 of the sanctuary matches in this sample. A nearer depth alone
does not distinguish valid foreground geometry from competing geometry.
Treat each part's actual transform, material and draw route separately
before changing coverage. The source packet, bindings and depths are
identified in the [report](attribution.json) and [packet hashes](packet.json).

This snapshot predates the live iris alignment. It documents one matched
frame, not the wall transition across playback.

## Live iris alignment

The fallback draws now take the iris angle from the validated shared scene
snapshot and reset to neutral when that snapshot is unavailable. The CPU
matrix check matched all 672 tested vane transforms against the original
Windows transform and Mac fallback with zero maximum error. No triangles
were removed.

The [matched 1440p test](live-iris-1440p.json) toggled only the fallback iris
angle under the same live camera, source scene and prefetched TLAS. At 2:34,
the first visit gained 28,792 source-ray pixels and lost 3,739 as the
fallback vanes moved to the live position. After seeking back it gained 29,467
and lost 1,030. Each gained ray pixel had a changed D32 value at that
coordinate. The 2:55 sample gained 1,891 and had no loss. At 1:45 and 4:10
the final image and depth were byte-identical across both settings. Toggling
back to the live angle restored the exact live color, depth and coverage on
all five samples. The full headless Mac integration check also passed with
the original source library and shared camera.

This change aligns the authored vane pose across renderer passes. The
unchanged sanctuary shell, the reported large blocking walls and actual
on-screen playback still need separate verification.
