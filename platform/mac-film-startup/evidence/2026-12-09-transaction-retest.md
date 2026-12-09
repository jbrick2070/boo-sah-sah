# Opening drawable transaction retest

The active M6 display was available for nine interleaved trials on
December 9. Every trial completed the controls scenario and recorded all
drawable callbacks. The opening still produced zero presentation timestamps
under all three treatments.

| Startup treatment | Trial 1 | Trial 2 | Trial 3 |
| --- | ---: | ---: | ---: |
| Usual presentation | 2 | 2 | 1 |
| Opening-only Core Animation transaction | 3 | 2 | 2 |
| Opening transaction after stable display-link ticks | 2 | 2 | 2 |

Every zero was on a consecutive initial drawable, starting at ID 0.
The optional audio gate released on a positive film frame zero while
the audio engine was stopped. Transaction presentation did not clear the
strict startup condition. Production presentation remains unchanged.
[Metal drawable presentation time](https://developer.apple.com/documentation/metal/mtldrawable/presentedtime)

The muted diagnostic used commit `2d90b18` with in-progress baked-cloth
files in the checkout. Its generated Swift SHA-256 was
`2a355f0b2913a75426b55a5c32618c7e634398c5586b9dd635def501b8853d45`.
The temporary windows and scoped display assertions closed automatically.
The [compact receipts](2026-12-09-transaction-retest.json) preserve each
trial's frame count, zero callback IDs and original trace digest.
This short run did not execute the strict six-minute audit or compare
composed film pixels.
