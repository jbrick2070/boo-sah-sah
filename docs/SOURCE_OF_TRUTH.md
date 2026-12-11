# Source of truth (set 2026-12-11)

- **Remote:** `origin` = `github.com/jbrick2070/boo-sah-sah`. `main` is the 2.4.2.0 release (b01f460). The Mac port lives on branch `mac-port`, **not pushed yet** (push needs the user's yes, and `/code-review` first).
- **One repo, one branch per platform (the user's rule, 2026-12-11):**
  - **5080 (Windows):** checks out `main` (2.4.2 release). Windows-only work, such as Reflex, goes on branches off `main` (for example `windows-reflex`), never on `mac-port`. Folder: `D:\boo-sah-sah`.
  - **Mac mini:** checks out `mac-port`. Folder: `~/boo-sah-sah`.
  - **4060:** no copy. Clone `main` (or the branch under test) into `C:\boo-sah-sah` when a test needs it, delete it afterwards.
- **Shared C++** (anything under `src/` or `include/` that both builds use) changes on the 5080 through `main`, gated by byte-identical `--film-captures` output, then the Mac runs `git merge main` into `mac-port`. Mac-only files (`platform/mac-taipei/`, `tests/mac-ref/`, `docs/MAC_*`) change only on `mac-port`.
- **Moving commits between machines until the push is approved:** `git fetch ssh://jab@10.55.0.2/Users/jab/boo-sah-sah <branch>` on the 5080, and `git fetch ssh://jeffr@10.55.0.1/D:/boo-sah-sah <branch>` on the Mac. Never edit the same branch on both machines at once.
- **Today (before card H1 runs):** both machines are still on `mac-port` and the 5080 folder is `D:\boo-sah-sah\mac-port-source`. The Dec 8-10 Windows WIP (Reflex files, e4e70db) sits inside `mac-port`; card W0 moves its Windows-side files onto `windows-reflex`.
- **Not copies of the source (leave alone):** `D:\boo-sah-sah\mac-port-regression-20261208` (the Windows build `boo_integration_tests.exe` used for reference captures), `D:\boo-sah-sah\spv-build` and `mac-ref-out` (scratch), `C:\fadester\release-drafts` (Store release files).
- **Cleaned up 2026-12-11:** the five Dec 8 slice folders, the old 1.1.7 clone `boo-sah-sah-review` and the first plan file were moved to `~/.Trash/boo-cleanup-20261211` on the Mac (recoverable). The slices had no unique source.
