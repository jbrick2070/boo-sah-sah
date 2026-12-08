# Mac film core checks

`bash platform/mac-film-core/run-tests.sh` compiles and exercises the original
seven-act cue parser, full-film camera evaluator, and procedural audio synthesizer
on macOS. The temporary build adapts the cue parser's Windows SHA-256 call to
CommonCrypto and uses the shared audio source with its Windows-only paths guarded.
Two platform-independent helper functions are extracted from the shared Windows
translation units at build time, so the tests use their current implementation.
It does not change shared Windows files and removes its build directory on exit.

The checks cover cue boundaries, reveal positions, camera determinism and finite
values, and all 360 seconds of procedural synthesis plus seeking in both editions. They do not render
the film, test real audio playback, or establish complete audiovisual parity.
