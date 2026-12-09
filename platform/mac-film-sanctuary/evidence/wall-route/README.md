# Background route comparison

The experimental Mac player previously used the Taipei prototype background
before 150 seconds and again from 195 seconds, with the source-derived sanctuary
sky between those times. The prototype contains unrelated geometry. The Mac
images here are after extending the nighttime sky route to 90–245 seconds and
suppressing the prototype orchid in the separate experimental film shader.
They show the authored terrace, columns and city at 148, 154 and 196 seconds.
The Windows captures show the open terrace and skyline at the same times. This
is a visual comparison, not proof of image parity or a full-film test.

The Mac images were generated at 640×360 offscreen with codec disabled by
`BOO_CAPTURE_ORCHID=1 bash platform/mac-film-integration/verify.sh /tmp/boo-orchid-final.png`.
The check also verified route/depth boundaries and the 150–195-second spotlight
cue. The shader still uses fallback director inputs. The Mac flower is opaque
at 148 and 196 seconds; Windows uses transmissive petals. City detail, lighting,
materials and other scene effects also differ. The Windows 196-second image
contains another visible flower image at left; its cause is not established by
this comparison. No frames from the old Mac route were retained in this set.

Windows captures were created on the RTX 5080 over the direct wired link with
`Release\boo_integration_tests.exe --film-captures --film-capture-seconds 148,152,194,196 --no-activate --capture-dir build\mac_walls_capture`
and a separate invocation using `145,154,195,197` and
`build\mac_walls_exact_capture`, both from
`D:\boo-sah-sah\mac-port-regression-20261208`. The test reported native
1440p raster capture, repeat and clean-feed checks passing. Exact executable
and source provenance were not re-established for these captures. The Windows
PNGs were resized to 640×360 with macOS `sips`; the retained Mac PNGs are the
original output. Source Windows PNG SHA-256 hashes, before resizing:

- 148: `8f326b352ba8abf7a76d7815605de42927d9ecd7c6f3d872c6505e1bf3dd8ad0`
- 154: `46580325d9a4249c929a988fc74d1d12b4d213e2f16d92ec192cf26f1898d8d5`
- 196: `e648f58cb16136dd1c6889a93c98ae0a9de6b91d3c983ca4739d2e9750dff82b`
