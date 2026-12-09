# Experimental Shanghai river sky

This module ports the Family film's Shanghai river-insert raster sky
for 82–90 seconds. Windows selects act 0, zero daylight and river scene time
`filmTime - 36` seconds for these shots. With froxel fog disabled, it uses the
same nighttime sun bearing and scattering lookup as the sanctuary, without
its spotlight haze, and the original full-detail procedural clouds. The cloud
tensor tint uses neutral 0.5. The source's optional froxel-enabled exterior
city glow and volumetric fog are not implemented here.

The background writes the source's 3200-unit far distance. Original city
lighting, water, clouds' scene shadows, birds and river vessels remain
incomplete. The experimental film graph and player route this sky at 82–90
seconds; a missing shader selects the reported neutral fallback. Onscreen
playback has not yet been checked.

`bash platform/mac-film-shanghai-sky/verify.sh` checks table drift, six GPU
sky samples and four cloud samples against independent double-precision
source-formula calculations, and an offscreen render using the 86-second
Shanghai camera. On the M6, sampled maximum errors were 0.00000030 and
0.00000188 respectively, and the rendered sky had finite, varied pixels and
uniform 3200-unit background depth.

The integrated experimental graph compares the sky against its neutral
fallback and a wired Windows reference at 86 seconds. It checks the exact
82/90-second sample boundaries, actual 3200-unit background depth and a
missing-shader fallback. The earlier isolated comparison used a temporary copy
of the graph; the integrated graph produced the same retained comparison values. Whole-frame RGB MAE was 27.330→19.498 in 8-bit sRGB code values; see
`evidence/README.md` for capture provenance, exact method and limitations.
This does not establish image parity, onscreen playback or frame rate.
