# Family / Midnight edition foundation

The current player remains **Family** and does not expose an edition switch.
A coherent Midnight mode cannot yet be enabled: original Windows changes the
synth, caption dialogue, director features and analytical audio, hero orchid
motion, source Scene flags, particle and neural-field seeds. Current Mac paths
include Family-only fallback shaders and mesh poses; optional shared-scene,
original opaque/glass/ray and particle paths have partial edition inputs, but
those inputs are not propagated through the entire player or all fallbacks.
The camera implementation is shared, though its director inputs can differ by
edition. Cross-scene image, audio, timing and quality parity remain unverified.
Switching only a subset would present an inconsistent film.

`EditionState` is a small lock-free source of an edition plus monotonically
increasing generation in one atomic token. Family starts at token 0; the low
bit selects Midnight. An unchanged selection does not advance the generation,
and returning to a previous edition produces a new token. Future graph work can
pass one token through the frame and reject stale asynchronous scene/ray/camera
results; this module does not yet connect that token to those consumers.

The experimental mixer/coordinator now expose a Family-default edition target,
requested token and callback-applied token. The source callback reads one
snapshot per buffer and passes the selected edition to both instances of the
original shared procedural synth. The source synth performs its own smooth
edition transition. Bundled and custom recordings are not replaced or
resampled by this control. Callback acknowledgement means the synth target was
set; it does not mean the crossfade has completed or the audio reached the
listener. Player UI does not change this setting. The explicit-edition caption
bridge evaluates both original caption tracks, but the player still calls its
Family-only compatibility entry point.

Run without an output device or player window:

```sh
bash platform/mac-film-edition/verify.sh
bash platform/mac-film-captions/verify.sh
bash platform/mac-film-scene-constants/verify.sh
bash platform/mac-scene-evaluator/verify.sh
bash platform/mac-film-audio/verify_coordinator.sh --offline
bash platform/mac-film-audio/verify_manual_soundtrack.sh
```

On this M6, the edition test checks 100,000 concurrent changes and stale-token
handling, Family defaults, an unchanged real FLAC block, an original Midnight
synth passage and Midnight→Family→Midnight sample transitions against the
same Windows synth, with zero maximum error in the sampled blocks. It also
checks coordinator target/callback acknowledgement. The captions test compares
28,804 Family/Midnight and on/off timestamp cases to the shared original; the
existing source Scene and evaluator tests include both editions across cues.
These are isolated/offline checks, not evidence that Midnight is running in the
player, that the callback target is audible, or that the full rendered film has
edition fidelity. No GPU timing or visual quality claim follows from them.

The source tensor phase and its scene/camera input have now gained optional
edition-generation guards. See `../mac-film-tensor/README.md` and
`../mac-film-shared-camera/README.md`. This remains a partial route: the current
player never selects Midnight, fallback mesh pose and other legacy shaders have
not been fully converted, and complete edition rendering has not been checked.
