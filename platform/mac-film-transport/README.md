# Isolated original film transport and end-fade policy

The current experimental Mac audio coordinator wraps its film clock at 360
seconds. The original Windows full-film setting defaults to one-shot playback:
the timeline reaches 360 seconds, stops and offers Play Again. For non-looping
full-film playback outside Explore and a custom loop range, Windows computes a
linear gain over the final eight seconds and sends it to `AudioEngine`, which
smooths its gain. Loop mode does not use that fade. These are materially
different behaviors; this module is an isolated preparation step and does not
change the running Mac player or its existing loop behavior.

`FilmTransport` compiles the original shared `src/core/clock.cpp` directly. A
small include-path-only compatibility header supplies the two Windows QPC
calls with `std::chrono::steady_clock` for this Mac probe; the clock itself is
not copied or changed. The original `src/app/main.cpp` end-fade decision is
extracted into `OriginalEndFade.inc`; `extract-fade.py --check` rejects source
drift. The policy fixes the source's full-film cue sheet at 48 kHz and expects
a monotonically increasing **presented output sample count**, including paused
or muted output, rather than the Mac coordinator's wrapped film position. It
rejects backwards counts. An explicit audio-epoch rebase preserves the last
film position when a stopped presentation source is restarted with a new count.
All transport calls belong to one control thread.

Windows exposes a subtle paused-seek discrepancy: its first tick after a seek
reports transient `Seeking`, and its per-tick audio pause expression checks only
`Paused` and `Ended`. That literal source decision is retained separately as
`sourcePauseAudio` for comparison. The intended Mac-facing `holdAudio` uses
the underlying stable transport state, so a paused seek stays held and silent.
The policy does not itself issue audio commands, apply the gain, manage replay
UI, render the last frame, or prove presentation timing.

`PresentedSampleMap` is a separate bounded prototype for mapping source callback
host times and consecutive output-frame counts to an estimated presented count.
It has one callback producer, concurrent readers, 256 atomic slots, an explicit
latency, timeline tag and route epoch. `beginEpoch` and `invalidate` require the
producer to be stopped; stale, malformed, out-of-order or unavailable data
must hold the previous presentation rather than extrapolate. `clockDriver`
rejects counts outside the signed range used by the original clock. Overlapping
host timestamps can produce a backwards estimate; the transport rejects it.
This is an estimate based on supplied times and latency, not an acoustic
measurement. The current `ManualSoundtrack` callback does not yet publish the
required monotonic count, so this map is not connected to it.

Run the source and offline audio checks with:

```sh
bash platform/mac-film-transport/verify.sh
```

On the M6, the checks compiled the shared source clock and validated all seven
act starts and the film end from `assets/cues/film_360s.json`, including the
sample immediately before each boundary. They checked one-shot stop/restart,
pause, paused seek/resume, the 352–360 second fade, Explore and loop bypass,
loop wrap and phase-reset indication, custom loop range, invalid input and
route rebasing. The presentation-map check exercised latency boundaries,
seek tags, more than 360 seconds of non-wrapping counts, stale data, an invalid
or overlapping timestamp, and 50,000 publications with a concurrent reader.

A separate offline test used the real `FilmAudioCoordinator` and original FLAC
files. Seven act-start seeks kept the song position continuous; a paused seek
held the song and produced zero samples after the existing pause ramp. A
synthetic host-time/count sequence aligned the proposed transport with each
source block. At the film end the test deliberately confirms that the current
coordinator **still wraps** while the isolated one-shot policy stops. It did
not create a window or send audio to a device.

Integration still requires a safe monotonic counter and latency mapping in the
actual callback, epoch and seek ownership, application of the end gain with
appropriate smoothing, a stopped/presented last-frame policy, Play Again and
optional loop controls, route recovery, and regression checks under real
playback load. In particular, do not derive this driver by unwrapping the
current modulo film position around a seek or underrun. The isolated checks do
not verify audible timing, six-minute playback, full film quality, Windows
regressions or performance.
