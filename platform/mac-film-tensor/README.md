# Source film tensor inputs

The original full-film mesh shader samples a 320×180 field for the sanctuary pool, ribbon and other materials. The standalone Taipei preview uses a different three-cue sheet, so its cue seed is not suitable for the seven-act source shader. `FilmTensorCueSheet` loads the Family full-film cue sheet, validates its contiguous sample boundaries, and reproduces the source `mixDeterministicSeed` byte-for-byte with wrapping arithmetic. Non-Family, malformed or missing sheets are unavailable instead of silently claiming an original seed.

The experimental graph dispatches the existing Metal 4 64-layer SIREN immediately before the opt-in original opaque overlay, using the film time, current reveal and active full-film cue phase. It binds the resulting texture to that overlay. On unsupported hardware or when neural execution is disabled, it dispatches the existing scalar field instead. Missing/invalid cues or inconsistent time/sample input use the bridge's neutral zero field. This does not change the default scene when the overlay is off; original glass, cloud tint, and the normal simplified mesh renderer still have separate integration work. Encoding is not proof of completion, display or full-film image parity.

Run `bash platform/mac-film-tensor/verify.sh` on the Mac. It compares cue seeds and boundary routing with the original C++ cue parser, runs the scalar Metal kernel against independent source-formula checks, and (on supported GPUs) checks the neural field at 105, 148, and 154 seconds plus seek back to 105 against the CPU SIREN reference. This is functional offscreen testing; it makes no performance claim and can contend with playback. It builds under a temporary directory and cleans it afterward. The existing full graph verification exercises texture consumption separately when the original diagnostic shader library is available.

The source phase helper also supports the Windows Midnight offset. Its test
extracts the phase expression directly from `live_accelerators.cpp` and compares
both editions bit-for-bit across all 256 low seed bytes and authored cue
boundaries. A separate guard checks sample, timeline, edition bit and full
generation for both scene and camera. The optional graph path uses a validated
shared camera's edition; a missing or stale strict-edition input selects its
neutral zero field. This is preparation for a future coherent edition switch;
the current player remains Family. The scalar fallback does not become the
original neural field, and encoding is not display proof.
