# Same-run 154-second category attribution

At frame 7,392,000, 640 × 360, the graph depth captured by the attribution fixture matched its own ray-packet depth byte for byte. Original primary depth covered 173,806 pixels; 152,196 were ray-shaded and exactly matched graph depth. On the remaining 21,610, graph depth was nearer. Category depth equality attributed all 21,610 with no ties in this capture:

| Nearest fallback category | Missing source pixels |
| --- | ---: |
| Microbial sanctuary | 20,328 |
| Taipei kit | 765 |
| Parcel | 358 |
| Orchid | 92 |
| Cathedral | 67 |
| Generated city or dawn | 0 |

There were 862 one-ULP and 20,606 greater-than-256-ULP missing pixels. Most large separations belong to sanctuary or parcel and can be valid foreground occluders; category equality alone does not establish duplicate geometry. The prior captured 154-second scene had 52,778 missing pixels and a different live director camera; the new packet's Scene values differ. Thus counts from the two packets must not be mixed or used as universal scene behavior. No fallback geometry was removed, no global depth tolerance was introduced, and no speed claim follows.

`attribution.json` gives category and ULP counts; `primary-depth.json` gives the source coverage; `packet.json` contains input SHA-256 values; `provenance.json` records the source-library and instrumented-graph hashes. The compact image colors the source-only depth gaps. This is one opt-in experimental ray frame, not complete film parity or playback verification.
