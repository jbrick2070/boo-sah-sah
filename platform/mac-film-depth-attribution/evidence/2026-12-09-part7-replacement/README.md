# Taipei part 7 depth replacement

The 2026-12-09 M6 comparison used a private copy of the graph. The candidate
omitted a single fallback submesh, Taipei part 7 material 1, after comparing
the ordered vertex bytes in the fallback's actual buffers with the source
mesh. The corresponding source draw had to match the indexed range and
current placement transform. The source still rendered the same triangles
and used strict depth equality for ray shading. Other geometry kept its
usual route.

The baseline and candidate used matching live camera and audio inputs at the
same sample. The split ray output's coverage was compared before spatial
filtering. All newly shaded pixels were at coordinates where the pre-ray D32
value changed. Existing ray coverage was preserved in the tested frames.

| Film time and order | New ray pixels at 640 × 360 | New ray pixels at 2560 × 1440 |
| --- | ---: | ---: |
| 2:34, first visit | 456 | 600 |
| 4:10 | 0 | 0 |
| 1:45 | 1 | 557 |
| 2:55 | 0 | 0 |
| 2:34, after seeking back | 377 | 7,418 |

At 4:10 the candidate retained the fallback part, and final color and depth
matched the original. Flipping one bit in the geometry supplied to the
certificate likewise preserved exact original color, depth and ray coverage.
At each active sample, forcing an error after the source draw restored final
color and D32 byte for byte to an independently rendered complete fallback
frame. Both sizes retained the High four-path marker on eligible source
frames. The camera can vary after a seek, so the two visits at 2:34 are
separate matched comparisons. The [360p](360p.json) and [1440p](1440p.json)
records preserve per-frame counts, hashes and input provenance.

This establishes a depth conflict and safe recovery for one confirmed
duplicate. The script changes only its private graph. The larger overlap with
the microbial sanctuary and the user-reported blocking walls and flashing
textures still need investigation. These offscreen samples establish no
playback or frame-time qualification.

After aligning the fallback iris with the live source, a
[second 1440p run](1440p-after-iris.json) recovered 2,871 ray pixels at
2:34 on the first visit, 318 at 1:45 and 2,214 after seeking back to 2:34.
No existing ray pixels were lost in these comparisons. The corrupted
geometry guard and injected rollback passed again.
