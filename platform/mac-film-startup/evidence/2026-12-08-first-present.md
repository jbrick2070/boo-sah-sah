# First-positive-presentation startup experiment

An isolated instrumented player was built at HEAD
`c068ee646e9f69689652cdf7f3abd2fca3a617be` with temporary gate code. The audio
engine remained stopped and the film and track positions remained zero until a
positive Metal presentation callback for the opening frame. Five separate muted
runs used the default graph and an independently named temporary window; the
window and scoped display-sleep assertion were cleaned up after each run.

| Scenario | Submitted | Zero timestamps | Outcome |
| --- | ---: | ---: | --- |
| Start 1 | 130 | IDs 0, 1 | Controls completed |
| Start 2 | 130 | IDs 0, 1 | Controls completed |
| Pause before first receipt | 148 | IDs 0, 1 | Pause held; controls completed after resume |
| Seek before first receipt | 130 | IDs 0, 1 | Seek deferred until first receipt; controls completed |
| Close before first receipt | 1 | ID 0 | Cancelled with audio engine stopped |

All submitted GPU commands completed and all drawable callbacks arrived. Every
pre-release submitted drawable used frame zero while the audio engine was
stopped, with film and soundtrack heads at zero. These checks protect the
opening content in these short runs. They do **not** eliminate the zero
callbacks: each complete run still fails the unchanged strict audit, and no
six-minute, acoustic, hidden-window or output-route test was performed.

Raw traces and logs: `/tmp/boo-first-present-e9awfwn9`. The generated temporary
main had SHA-256
`64c513d26f3f6d762e39dc951bd20674dbd4a0875914e1bf83aeb5ab93fb8895`.
Trace SHA-256 values, in table order:

- `292ef1e20c3010704966645e20113fbfcd4817f16a93bd76746425f18eedcbee`
- `dc353c01b969b1d20951b170256a21c1d02eaa0ef3d3523dc46c264b2963db2a`
- `6e7b354171b96d205a9540bbac384d212d32b68c5aacaf35565a25548f2381f9`
- `6fa29a0fedf1ad0220b1bfc48b7c3d017f1a50e3aa8633b9e25e485de080a6df`
- `a759b4bbccc8e27789a2dd1a677c8f6098c3712e0dbb655dc687de206be9f710`

These were diagnostics, not qualified audit runs: the offline-audio-reference
flag was false and the working tree contained in-progress files. No threshold
was relaxed and no zero timestamp was filtered. The subsequent opt-in player
integration needs its own build, control and output-device checks; this evidence
alone does not establish its reliability.
