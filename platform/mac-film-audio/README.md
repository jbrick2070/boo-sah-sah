# Streaming procedural film audio foundation

`FilmAudio` streams the original shared `AudioSynthesizer48k` through an `AVAudioSourceNode` and `AVAudioEngine`. The synth is configured for the full 360-second timeline and runs at 48 kHz stereo; it generates bounded 512-frame chunks directly in the source callback instead of producing a six-minute PCM file. Start and stop the player from one control thread. The source node defaults to normal mixer gain, and the player exposes pause, mute, Family/Midnight edition, and seek requests. A seek is applied on a source callback boundary. At the end of 360 seconds the transport wraps with the synth's seek crossfade. While paused, the transport holds; after the synth's fade, resume realigns it to the held position.

This is a foundation and is **not yet connected to the film player**. In particular:

- `renderedFrame` is the source-render head. It can lead sound reaching the speakers because of engine and device buffering. `estimatePresentedFrame:` provides a separate conservative timing estimate described below; neither is a verified speaker-presentation clock. Seek and pause requests are acknowledged at source rendering, not at the audible output.
- This uses the original **procedural synthesizer**, not the Windows application's four bundled FLAC/MP3 soundtrack tracks, track selection, switching or custom-audio decoding. Those playback behaviors still need a Mac port and verification.
- The hardware test below mutes this engine's mixer to avoid playing audio during automated verification. It verifies that the output device requests source frames; it does not establish audible speaker output, physical endpoint-switch recovery, interruption handling, or six-minute stability.
- There is no direct timing benchmark under a full renderer load, no sample-accurate presentation latency compensation, and no user-facing UI or bundled application in this directory.

## Bundled soundtrack foundation

`SoundtrackPlayer` is a separate AVAudioEngine/AVAudioPlayerNode component. It opens the four existing original FLAC assets in place through `AVAudioFile`, requests 48 kHz stereo playback, and does not create a full-file PCM copy itself. AVFoundation's internal buffering has not been measured. It requires all four files to open in the expected format and reports an error otherwise; Windows' missing-track fallback is not yet implemented. No soundtrack assets are copied or modified.

Slot 1 is selected initially. Slots 1–4 select the original tracks, slot 0 signals that the host should use its procedural synth, and forward/backward cycling follows `1 → 2 → 3 → 4 → 0 → 1`. On track completion, the album advances `1 → 2 → 3 → 4 → 1`; generation checks prevent a late completion from overriding a newer selection. The component supports pause and explicit **track** seeking. Calls that change playback are made from a single control thread; completion handling is dispatched away from the audio callback. `trackFrame` is based on the player's render timeline and is not a verified speaker-presentation clock.

This component is not wired into `FilmAudio` or the experimental film player. The host still needs to coordinate slot 0 with the synth and the film timeline; film seeks must not accidentally seek an active song, as the Windows film keeps songs continuous across scene cuts. Automatic album advance prequeues a track ahead and starts the original 768-frame raised-cosine overlap 1,200 frames before the end, including the original 50 ms track seam envelopes. It retains only short seam/overlap buffers rather than full decoded tracks. Track-status callbacks occur after rendering the overlap and are not an audible presentation clock. Initialization and unusual near-end seeks currently perform short synchronous FLAC reads on the control thread.

Manual track selection and soundtrack seeks still stop and restart the player immediately, without the Windows mixer's clickless transition. A trial that prepared the overlap and restarted one player node produced a measurable live gap, so it was not retained. Switching to or from slot 0 still needs a crossfade with the separate procedural synth. Custom tracks, independent missing-file fallback, end-of-film fade, route recovery, audio/visual clock synchronization, and full-film listening remain open.

`SoundtrackCrossfade.hpp` and `SoundtrackTransition.mm` prepare the short FLAC ranges used by automatic advance. `verify_crossfade.sh` compares 1,200 outgoing, 768 overlapping and 1,632 incoming samples with the shared Windows synthesizer. `verify_transition.sh` queues those ranges and the next file segment through offline AVAudioEngine for all four album transitions; `verify_transition_live.sh` captures one prequeued transition through a muted device-render tap. On this M6 those checks passed, with maximum reference error `2.98e-8` for the synth math and zero difference for the queued samples. The actual `SoundtrackPlayer` was also checked at all four boundaries offline and at one boundary using a muted live render tap. These checks establish continuity at the sampled engine tap, not audible speaker output, long-running stability, or clickless manual switching.

Run the soundtrack checks from the repository root:

```sh
./platform/mac-film-audio/verify_soundtrack.sh --offline
./platform/mac-film-audio/verify_soundtrack.sh --live
```

On this M6, the offline engine matched direct `AVAudioFile` decoding with the original seam applied at the beginning and exactly at the 30-second point of each FLAC. It also matched the queued automatic boundary samples for all four pairs and passed slot cycling and invalid-request checks. The live test muted its own mixer and observed playback progress, pause, paused seek, every automatic album transition and suppression of a stale completion; its player-node tap captured the first automatic boundary as a contiguous 3,856-frame sequence. It did not check audible playback, manual-switch clicklessness, end-of-film behavior, route changes, or sustained playback under renderer load. Both tests compile to a temporary executable and remove it after use.

Run from the repository root with Xcode command-line tools installed:

```sh
./platform/mac-film-audio/verify.sh --offline
./platform/mac-film-audio/verify.sh --live
```

The offline test drives AVAudioEngine's manual-render mode. On this M6 it matched direct calls to the original shared synth exactly at eight positions covering the seven acts in both editions, and passed pause/resume, seek, end wrap, and mute checks. A live test started the actual device-output engine and passed estimated position progression, pause, paused seek to 150 seconds, resume, stop invalidation, and simulated engine-configuration notification and restart. One run reported a downstream latency of 1.250 ms and an approximately 20.5 ms difference between the source head and estimated presentation position. This difference is derived from two nearby software readings; it is not an acoustic measurement. The test executable is created in a temporary path and removed after each run.

## Presentation estimate

For each rendered source segment, the callback records its logical timeline start, 48 kHz frame count, pause state, and the valid HAL host timestamp for that segment. The reader finds the segment covering `mach_absolute_time() - outputPresentationLatency`, then advances from that segment's timeline start by the elapsed host ticks converted to 48 kHz frames; paused segments hold their position and wrap segments restart at frame zero. `outputPresentationLatency` is Apple's reported **maximum downstream render-pipeline latency**, read after engine start. It is not a measured device or acoustic delay. The model assumes the source callback timestamp can be paired with that latency; it has not been validated against physical loopback and should be treated as an estimate. Seeks and loop transitions use the synth's crossfade, so there is no single exact audible position during the overlap.

The estimate returns unavailable when timestamps are missing or too old, the engine is stopped, or the timing map is invalid. An AVAudioEngine configuration notification or a CoreAudio default-output-device change invalidates the map; the control thread must stop and restart the engine to refresh latency before using it again. If registering the default-output listener fails, the estimate remains unavailable. The simulated-notification test checks invalidation and restart, but a real device/route change has not been tested. A latency change that arrives without either observed event, unusual device buffering, sample-rate conversion, wireless output, and acoustic delay can all reduce accuracy. This is not yet validated for A/V synchronization.

Apple API references: [AVAudioFile](https://developer.apple.com/documentation/avfaudio/avaudiofile), [AVAudioPlayerNode](https://developer.apple.com/documentation/avfaudio/avaudioplayernode), [source-node render callback and HAL timestamp](https://developer.apple.com/documentation/avfaudio/avaudiosourcenoderenderblock), [output presentation latency](https://developer.apple.com/documentation/avfaudio/avaudionode/outputpresentationlatency), [audio engine configuration changes](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/avaudioengineconfigurationchange), [AVAudioEngine and manual rendering](https://developer.apple.com/documentation/avfaudio/avaudioengine).
