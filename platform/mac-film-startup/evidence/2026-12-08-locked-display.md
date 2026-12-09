# Opening-frame transaction experiment

The earlier test found at least one zero presentation timestamp even after
the window was visible with a stable drawable size. The new isolated treatment
uses [MetalKit transaction presentation](https://developer.apple.com/documentation/metalkit/mtkview/presentswithtransaction)
while the optional opening-frame gate is waiting. It commits the command
buffer, waits for scheduling, and calls `present()` on the drawable. The player
then returns to ordinary presentation after the first positive timestamp. The
diagnostic can also wait for ten stable window display-link ticks before
trying the first transaction. Production code and the strict audit are
unchanged.

At 23:17 local time on 2026-12-08 the generated player compiled from
`fa1cecad48612d292ab735ae978c9f435864a722` with the order-probe changes in the
working tree. During the baseline, 899 callbacks returned a zero timestamp
and one drawable was outstanding at timeout. Frame zero and the stopped audio
engine were held. The Mac reported a locked on-console session. The run was
stopped during the first transaction trial; it produced no transaction trace.
It yields no comparison and does not explain the two startup callbacks in the
earlier unlocked six-minute audit. The temporary diagnostic player closed
and its display assertion ended.

The generated Swift SHA-256 was
`2a355f0b2913a75426b55a5c32618c7e634398c5586b9dd635def501b8853d45`.
The raw baseline trace in `/tmp/boo-startup-order-y_7onjwc` had SHA-256
`50b53e75297f3cb38ba4609464ac93aefaa60aa7493099f34cc19a333664da66`.
The updated probe checked the same reported lock state and exited with
status 3 before opening another window.
