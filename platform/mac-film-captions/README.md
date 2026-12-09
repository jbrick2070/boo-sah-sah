# Original Family captions and closing card

The experimental player now displays the original Family edition's captions,
on by default like Windows. **K** toggles dialogue captions; the closing card
still appears from 351 seconds through the six-minute hold when captions are
off, as in the original. Caption text, cue windows and fade alpha come directly
from `boo::evaluateFilmCaption` in `src/core/cues.cpp`. The player uses its
estimated presented film sample and holds the current caption when that clock is
unavailable; it does not extrapolate. It does not claim acoustic A/V sync.

The caption is an AppKit subview over the Metal player view. Its layout and
font approximate the original HUD instead of reproducing the Windows glyph
shader. The original source's Midnight edition captions are not exposed: the
Mac film still uses Family and does not yet implement the complete Midnight
visual/audio behavior. An explicit-edition source bridge is available for a
future coherent player-wide switch, but is not used by current playback. Localization and other Windows HUD controls are also
unported. No real-window readability, clipping, frame presentation or human
visual comparison has been performed. A clean Syphon texture is supplied to
the publisher before AppKit composition, so the caption is not intentionally
part of that output. The code/wiring check covers this separation; the actual
caption's exclusion has not been tested in a live player capture.

Run `bash platform/mac-film-captions/verify.sh` without a player window. It
compares the Mac C bridge against the shared original evaluator at 28,804
on/off and Family/Midnight timestamp combinations, checks disabled dialogue and the always-on final card, and
fails closed if the player's default, toggle, clock or clean-texture wiring
changes. `bash platform/mac-film-core/run-tests.sh` and
`bash platform/mac-film-playback-audit/verify.sh` cover the shared cues and
instrumented-player wiring. An isolated Syphon graph/client test, using the
cached pinned framework and no player window, also matched all 921,600 bytes
at 48, 86, 175 and 350 seconds while a synthetic UI/codec marker changed the
displayed target. That validates the underlying clean graph path, not a
capture of this particular AppKit caption.
