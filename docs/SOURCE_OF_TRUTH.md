# One source tree for Windows and Mac

Use `main` at [jbrick2070/boo-sah-sah](https://github.com/jbrick2070/boo-sah-sah) for both applications. The Windows release baseline is `b01f460`. The staged Mac build 5 was audited separately at `9df4354`. Later changes to main do not update that package.

- Keep one integration writer. Build Windows from the same tracked bytes and synchronize only after checking for local edits. The active Mac app is in `platform/mac-taipei`.
- For a shared change, check the Windows baseline, hardware build, cue manifest and repeat captures. Rebuild the Mac shader cache on shader changes and run the film, audio, sandbox and reference gates. Keep latency reports separate from image comparisons.
- Preserve previous research through the `archive/mac-native-port-ae984f5` tag. Read its evidence and port narrowly. Never run archived automation or merge its player into main. The old Windows Frame Warp prototype is historical. [Reflex status](REFLEX_STATUS.md) describes the supported path.
- Keep the working prototype, staged installers, local QA exports and user work outside branch cleanup. A source push does not authorize Store submission, release publishing or a Steam upload.
