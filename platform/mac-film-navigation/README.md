# Source-aligned film navigation

The experimental Mac player reads its packaged `cues/film_360s.json` and offers
seven-act navigation with **N** and **P** (wrapping at either end), **R** to
restart, left/right arrows to seek two seconds and Shift-left/right to seek ten
seconds. While paused, comma and period step backward or forward by one 60 Hz
frame (800 samples at 48 kHz); they do nothing while playing. All these controls
use the player's normal seek path, so it invalidates codec, clean-output and
director state and keeps the selected soundtrack at its current position. The
latest requested seek is the base of any subsequent seek until its matching
audio timeline is presented; stale acknowledgements do not cancel it.

Up/down arrows and equals/minus adjust the player volume by five percentage
points, clamped to 0–100%, as in the Windows controls. The status line displays
the selected level; the existing mute control remains separate. This changes
only this player's mixer and never the Mac's system volume.

The act lookup follows `findSceneIndexAtSample` in `src/core/cues.cpp`, with
cue starts and ends read from the original asset. The control intervals and
paused-only step come from `src/app/main.cpp` and `src/core/clock.cpp`. The
Mac player clamps manual seeks to its last renderable sample, one sample before
6:00; the natural one-shot ending is unchanged. It deliberately keeps paused
seeks silent, instead of the Windows clock's transient audio-unpause command.
The cue asset must contain contiguous seven-act, 48 kHz, 360-second data;
invalid or missing cue data fails player startup rather than guessing.

Run without opening a player or sending audio to a device:

```sh
bash platform/mac-film-navigation/verify.sh
bash platform/mac-film-transport/verify.sh
bash platform/mac-film-playback-audit/verify.sh
python3 platform/mac-film-playback-audit/run.py build --allow-dirty --with-rays
```

The navigation test exercises act boundaries and wraparound, seek intervals,
frame steps, invalid cues, repeated pending seeks and volume boundaries. The real audio coordinator
is exercised offline with seven cue seeks and two queued paused 800-sample
steps, checking timeline selection, held soundtrack position and silence.
The player is compiled in an isolated temporary bundle. Keyboard delivery,
on-screen presentation, acoustic playback and real-time A/V sync still require
an actual interactive test. Custom soundtrack import, edition selection, the
Windows full set of presentation controls and complete visual parity are not
implemented by this change.
