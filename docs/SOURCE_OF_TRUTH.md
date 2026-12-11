# Source of truth (set 2026-12-11)

- **Remote:** `origin` = `github.com/jbrick2070/boo-sah-sah`. `main` is the 2.4.2.0 release (b01f460). The Mac port lives on branch `mac-port`, **not pushed yet** (push needs the user's yes, and `/code-review` first).
- **Working copies, one per machine, same branch:**
  - Mac mini: `~/boo-sah-sah/mac-port` (Mac port work happens here).
  - 5080: `D:\boo-sah-sah\mac-port-source` (Windows builds, reference captures, Reflex work).
  - 4060: none yet. Clone `mac-port` into `C:\boo-sah-sah` when a test needs it, and delete it afterwards.
- **Sync rule until the push is approved:** commit on the Mac, then on the 5080 run `git fetch ssh://jab@10.55.0.2/Users/jab/boo-sah-sah/mac-port mac-port && git merge --ff-only FETCH_HEAD`. Windows-side commits go the other way with `git fetch ssh://jeffr@10.55.0.1/D:/boo-sah-sah/mac-port-source mac-port`. Never edit the same branch on both machines at once.
- **Not copies of the source (leave alone):** `D:\boo-sah-sah\mac-port-regression-20261208` (the Windows build `boo_integration_tests.exe` used for reference captures), `D:\boo-sah-sah\spv-build` and `mac-ref-out` (scratch), `C:\fadester\release-drafts` (Store release files).
- **Cleaned up 2026-12-11:** the five Dec 8 slice folders, the old 1.1.7 clone `boo-sah-sah-review` and the first plan file were moved to `~/.Trash/boo-cleanup-20261211` on the Mac (recoverable). The slices had no unique source.
