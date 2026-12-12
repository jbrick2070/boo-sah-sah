# Source of truth (set 2026-12-11)

- **Remote:** `origin` = `github.com/jbrick2070/boo-sah-sah`. `main` is the 2.4.2.0 release (b01f460). The Mac port lives on branch `mac-port`, **not pushed yet** (push needs the user's yes, and `/code-review` first).
- **One repo, one branch per platform (the user's rule, 2026-12-11):**
  - **5080 (Windows):** checks out `main` (2.4.2 release). Windows-only work, such as Reflex, goes on branches off `main` (for example `windows-reflex`), never on `mac-port`. Folder: `D:\boo-sah-sah`.
  - **Mac mini:** checks out `mac-port`. Folder: `~/boo-sah-sah`.
  - **4060:** no copy. Clone `main` (or the branch under test) into `C:\boo-sah-sah` when a test needs it, delete it afterwards.
- **Shared C++** (anything under `src/` or `include/` that both builds use) changes on the 5080 through `main`, gated by byte-identical `--film-captures` output, then the Mac runs `git merge main` into `mac-port`. Mac-only files (`platform/mac-taipei/`, `tests/mac-ref/`, `docs/MAC_*`) change only on `mac-port`.
- **Moving commits between machines until the push is approved:** `git fetch ssh://jab@10.55.0.2/Users/jab/boo-sah-sah <branch>` on the 5080, and `git fetch ssh://jeffr@10.55.0.1/D:/boo-sah-sah <branch>` on the Mac. Never edit the same branch on both machines at once.
- **Layout now (card H1 done 2026-12-11):** Mac `~/boo-sah-sah` is on `mac-port`; 5080 `D:\boo-sah-sah` is on `main` (the local `mac-port` branch stays there too until the push). The Dec 8-10 Windows WIP (Reflex files, e4e70db) sits in `mac-port`; card W0 moves its Windows-side files onto `windows-reflex`. Windows scratch (not part of the repo): `D:\boo-scratch` (`dxc` = the SPIR-V-capable DXC, `spv-build`, `regression-release` = the Dec 8 Windows test exes, `promo` = LinkedIn/Reddit files that are in no git repo).
- **Not part of the repo (leave alone):** `D:\boo-scratch`, and `C:\fadester\release-drafts` and `hand-test-kit` (fadester's).
- **Cleaned up 2026-12-11:** Mac: the five Dec 8 slice folders, the old 1.1.7 clone and the first plan file are in `~/.Trash/boo-cleanup-20261211` (the user can empty it). 5080: deleted `C:\fadester\boo-sah-sah` (old 1.x, fully on GitHub), `D:\boo-sah-sah-backups`, the Dec 8 regression build and scratch folders (the user said GitHub is the archive).
