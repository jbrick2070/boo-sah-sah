# Streaming procedural film audio foundation

`FilmAudio` streams the original shared `AudioSynthesizer48k` through an `AVAudioSourceNode` and `AVAudioEngine`. The synth is configured for the full 360-second timeline and runs at 48 kHz stereo; it generates bounded 512-frame chunks directly in the source callback instead of producing a six-minute PCM file. Start and stop the player from one control thread. The source node defaults to normal mixer gain, and the player exposes pause, mute, Family/Midnight edition, and seek requests. A seek is applied on a source callback boundary. At the end of 360 seconds the transport wraps with the synth's seek crossfade. While paused, the transport holds; after the synth's fade, resume realigns it to the held position.

This is a foundation and is **not yet connected to the film player**. In particular:

- `renderedFrame` is the source-render head. It can lead sound reaching the speakers because of engine and device buffering. It is not a hardware presentation clock and does not establish audio/video synchronization. Seek and pause acknowledgements also refer to source rendering, not the audible output.
- This uses the original **procedural synthesizer**, not the Windows application's four bundled FLAC/MP3 soundtrack tracks, track selection, switching or custom-audio decoding. Those playback behaviors still need a Mac port and verification.
- The hardware test below mutes this engine's mixer to avoid playing audio during automated verification. It verifies that the output device requests source frames; it does not establish audible speaker output, endpoint-switch recovery, interruption handling, or six-minute stability.
- There is no direct timing benchmark under a full renderer load, no sample-accurate presentation latency compensation, and no user-facing UI or bundled application in this directory.

Run from the repository root with Xcode command-line tools installed:

```sh
./platform/mac-film-audio/verify.sh --offline
./platform/mac-film-audio/verify.sh --live
```

The offline test drives AVAudioEngine's manual-render mode. On this M6 it matched direct calls to the original shared synth exactly at eight positions covering the seven acts in both editions, and passed pause/resume, seek, end wrap, and mute checks. The live test started the actual device-output engine, observed 88 source callbacks, and passed pause, paused seek to 150 seconds and resume. The test executable is created in a temporary path and removed after each run.

Apple API references: [AVAudioSourceNode format and render block](https://developer.apple.com/documentation/avfaudio/avaudiosourcenode/init%28format%3Arenderblock%3A%29), [AVAudioEngine and manual rendering](https://developer.apple.com/documentation/avfaudio/avaudioengine).
