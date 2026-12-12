# G0: code review before the store (2026-12-11)

`/code-review` at the default level on branch `mac-port` against release `b01f460`, limited to `platform/mac-taipei/**`, the shared files the Mac build compiles (`src/audio/engine.cpp`, `src/core/cue_seed.hpp`, `src/core/cues.cpp`, `src/render/m1_post.hpp`, `src/render/siren_weights.hpp`) and the plan. Six findings.

| # | Finding | Class | Outcome |
|---|---|---|---|
| 1 | Encode error froze the player silently (leaked in-flight slot, stderr only) | Mac-only | Fixed [G0-fix]: slot released once, NSAlert, transport stopped |
| 2 | Scrub near the end wrapped the film to 0:00 (loop on, seek one sample before the end) | Mac-only | Fixed [G0-fix]: plays once, stops at 6:00, Space restarts; AVAudioPlayer cases added to `--selftest-transport` |
| 3 | Midnight edition changed the picture but played the Family score | Mac-only | Fixed [G0-fix]: both scores rendered and bundled, swapped on edition change at the same film time |
| 4 | `Info.plist` is a stub (no minimum OS, version, category, icon, encryption key, real bundle id) | Mac-only | Deferred to G1 |
| 5 | `src/audio/engine.cpp` wrapped in `#ifdef _WIN32`, `mixDeterministicSeed` moved to `cue_seed.hpp` (shared Windows source, from WIP e4e70db) | Shared `src/` | **User decision needed** before any push or merge to `main`; not edited here |
| 6 | Branch carries the unfinished Dec 8-10 Windows Reflex WIP (e4e70db: `frame_generation.cpp`, `reflex_warp.*`, `d3d12_context.cpp`, `window.cpp`, `settings.cpp`, `CMakeLists.txt`, `render.hpp` header-order bug) | Windows-only WIP | **User decision needed**; W0 fixed the header on `windows-reflex` only |

W-BUILD (Windows build and unit tests) was not run on `mac-port` because of finding 6's known header-order bug; it only matters if a shared-`src/` fix is approved.

Options for 5 and 6 before anything leaves this machine: (a) rebuild the publishable branch from `main` plus only `platform/mac-taipei`, the new tests/mac-ref data and the docs (the Mac build then needs `engine.cpp` guards, so ask for approval to carry that one small change, or move the Mac-only audio parts into a Mac source file); (b) keep the branch local and never push.

Evidence at the time of the review: `check.sh` CHECK PASS (28 film rows + 2 default-path rows, `m1/m1_slice-30` PSNR inf), `--profile-film` OK (worst p95 13.9 ms), `check-birds.sh` BIRDS OK, `check-bphys.sh` BPHYS OK.
