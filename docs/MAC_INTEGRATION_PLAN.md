# Mac integration plan: the richest tested app before release

Decided 11 December 2026. Goal: bring the useful work on `archive/mac-native-port-ae984f5` into the shipped app
(`platform/mac-taipei`), test it hard, and send Apple that build instead of 2.4.2 build 4.

## Unified source update, 12 December 2026

The [shared main workflow](SOURCE_OF_TRUTH.md) supersedes the former branch instructions. Build 5 stays staged at its audited revision. Later work, including optional ray diagnostics, belongs to a subsequent candidate. Keep one Mac writer and gate changes shared with Windows on both platforms. The remainder records the build 5 plan and historical review status.

## Build 5 starting point

- 2.4.2 **build 4** is waiting for Apple review, set to **manual release**. Do not release it.
- The new build stays version 2.4.2 and is packaged with `BOO_BUILD_NUMBER=5`.
- One fix is not yet committed: `Transport.swift` keeps the audio position fresh while the window is hidden.

## Method

**Port by hand, no git merge.** The other branch is about 80 experimental modules built around its own player
and the old 60-second preview. A merge adds folders without adding features, conflicts in 12 files of
`platform/mac-taipei`, and changes the Windows renderer. Keep the archive tag for reference. Never run its
scripts (some reach other machines).

Claude (Opus or Sonnet) writes the code. One writer at a time: every phase touches the same files.
Keep all changes inside `platform/mac-taipei`, so the Windows app is not affected.

## Phases, in order (commit each after its gate passes)

1. **Audio fix.** Gate, then commit.
2. **The four bundled songs.** The Windows app plays them by default. They run 225 to 234 s, so none can be the
   360 s film clock: keep the score player as the clock (silent while a song plays) and add a second player for
   the songs, advancing through the album, continuous across seeks and edition switches. Z / Shift-Z cycle the
   four songs and the generated score. Pause, mute and the end of the film apply to both. FLAC adds about 101 MB.
3. **Captions and closing card** (K toggles, on by default). Mac-only copy of the caption data; no change to
   `src/core/cues.cpp`. Translate through `platform/mac-taipei/strings/`, never `assets/strings`.
4. **Keys:** next/previous act (N/P), restart (R), paused frame step (comma, period), app volume. Keep the
   shipped ±5 / ±30 s seek. Every new command gets a menu item.
5. **Custom song import** (adds the read-only user-selected-file entitlement).

**Result (11 December):** phases 1 to 5 are in build 5. The hardware H.264 version of Signal Hijack was left
out: it only changes a small monitor picture in one scene, and the shader version already ships. Not yet checked
by a person: how the songs and switching sound, and picking a file in the song picker.

**Left out:** ray and path tracing (incomplete, switched on by environment variables), Syphon (fails under App
Sandbox), XPC output, probes, the experimental player, and the Windows cloth refactor.

## Gate for every phase

`build.sh`; `check.sh` (references unchanged); `--selftest-transport` with new cases; `--selftest-sandbox` on a
copy signed with the entitlements; `--selftest-film-core`; `check-bphys.sh`; `check-birds.sh`; `--profile-film`;
both editions; Arabic and one other language; all string files parse.

## Needs a person

The other branch's features have never been seen on screen or heard. Before release someone must listen to the
songs and switching, and look at captions and menus on an unlocked screen.

## Before Apple

1. `/code-review` of everything since `c7cad0d` (the build 4 source); fix findings; rerun the full gate.
2. Ship-readiness review.
3. Package build 5, check for quarantine attributes, run the sandbox test on the packaged app.
4. Ask the owner, then remove 2.4.2 from review, attach build 5 and resubmit.
