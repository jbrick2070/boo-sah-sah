# Streaming procedural film audio foundation

`FilmAudio` streams the original shared `AudioSynthesizer48k` through an `AVAudioSourceNode` and `AVAudioEngine`. The synth is configured for the full 360-second timeline and runs at 48 kHz stereo; it generates bounded 512-frame chunks directly in the source callback instead of producing a six-minute PCM file. Start and stop the player from one control thread. The source node defaults to normal mixer gain, and the player exposes pause, mute, Family/Midnight edition, and seek requests. A seek is applied on a source callback boundary. At the end of 360 seconds the transport wraps with the synth's seek crossfade. While paused, the transport holds; after the synth's fade, resume realigns it to the held position.

This is a foundation and is **not yet connected to the film player**. In particular:

- `renderedFrame` is the source-render head. It can lead sound reaching the speakers because of engine and device buffering. `estimatePresentedFrame:` provides a separate conservative timing estimate described below; neither is a verified speaker-presentation clock. Seek and pause requests are acknowledged at source rendering, not at the audible output.
- This uses the original **procedural synthesizer**, not the Windows application's four bundled FLAC/MP3 soundtrack tracks, track selection, switching or custom-audio decoding. Those playback behaviors still need a Mac port and verification.
- The hardware test below mutes this engine's mixer to avoid playing audio during automated verification. It verifies that the output device requests source frames; it does not establish audible speaker output, physical endpoint-switch recovery, interruption handling, or six-minute stability.
- There is no direct timing benchmark under a full renderer load, no sample-accurate presentation latency compensation, and no user-facing UI or bundled application in this directory.

Run from the repository root with Xcode command-line tools installed:

```sh
./platform/mac-film-audio/verify.sh --offline
./platform/mac-film-audio/verify.sh --live
```

The offline test drives AVAudioEngine's manual-render mode. On this M6 it matched direct calls to the original shared synth exactly at eight positions covering the seven acts in both editions, and passed pause/resume, seek, end wrap, and mute checks. A live test started the actual device-output engine and passed estimated position progression, pause, paused seek to 150 seconds, resume, stop invalidation, and simulated engine-configuration notification and restart. One run reported a downstream latency of 1.250 ms and an approximately 20.5 ms difference between the source head and estimated presentation position. This difference is derived from two nearby software readings; it is not an acoustic measurement. The test executable is created in a temporary path and removed after each run.

## Presentation estimate

For each rendered source segment, the callback records its logical timeline start, 48 kHz frame count, pause state, and the valid HAL host timestamp for that segment. The reader finds the segment covering `mach_absolute_time() - outputPresentationLatency`, then advances from that segment's timeline start by the elapsed host ticks converted to 48 kHz frames; paused segments hold their position and wrap segments restart at frame zero. `outputPresentationLatency` is Apple's reported **maximum downstream render-pipeline latency**, read after engine start. It is not a measured device or acoustic delay. The model assumes the source callback timestamp can be paired with that latency; it has not been validated against physical loopback and should be treated as an estimate. Seeks and loop transitions use the synth's crossfade, so there is no single exact audible position during the overlap.

The estimate returns unavailable when timestamps are missing or too old, the engine is stopped, or the timing map is invalid. An AVAudioEngine configuration notification or a CoreAudio default-output-device change invalidates the map; the control thread must stop and restart the engine to refresh latency before using it again. If registering the default-output listener fails, the estimate remains unavailable. The simulated-notification test checks invalidation and restart, but a real device/route change has not been tested. A latency change that arrives without either observed event, unusual device buffering, sample-rate conversion, wireless output, and acoustic delay can all reduce accuracy. This is not yet validated for A/V synchronization.

Apple API references: [source-node render callback and HAL timestamp](https://developer.apple.com/documentation/avfaudio/avaudiosourcenoderenderblock), [output presentation latency](https://developer.apple.com/documentation/avfaudio/avaudionode/outputpresentationlatency), [audio engine configuration changes](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/avaudioengineconfigurationchange), [AVAudioEngine and manual rendering](https://developer.apple.com/documentation/avfaudio/avaudioengine).
