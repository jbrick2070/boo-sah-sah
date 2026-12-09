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

## Experimental manual-switch mixer

`ManualSoundtrack` is an experimental mixer used by `FilmAudioCoordinator` and the experimental film player; it remains separate from `SoundtrackPlayer` and `FilmAudio`. A worker decodes FLAC into two fixed 65,536-frame stereo rings (about 1 MiB total); the source-node callback continues rendering the outgoing voice while the next one fills, then blends 768 frames with the raised-cosine curve. Slot 0 creates the original procedural synth at a supplied film frame. The callback does not open or decode files. Control calls must come from one thread, and requests arriving during a fade are coalesced to the latest request rather than reproducing Windows' multiple overlapping voices. The target begins when ready, not necessarily at the request timestamp.

Run `./platform/mac-film-audio/verify_manual_soundtrack.sh --offline` and `--live` from the repository root. On this M6 the offline render and a muted device-output source tap each captured 2,656 contiguous frames across a track 1→2 switch, matching the independently prepared FLAC transition exactly. Offline, both track 2→synth and synth→track 3 each matched 2,656 frames of a separately rendered synth and mixer reference exactly. All 12 distinct manual track-to-track directions also matched those references over 2,656 frames each, with no reported post-start underruns. These are short, unloaded engine tests, not listening tests or proof of uninterrupted output under renderer load. In particular, the independent synth mixer has not been compared sample-for-sample with the Windows synthesizer's shared reverb state; do not claim full Windows transition parity.

The same mixer now prefetches and advances through `1 → 2 → 3 → 4 → 1` with the original 1,200-frame lead when the next track is ready. It supports track-frame seek through the same crossfade and pause/resume through a 576-frame raised-cosine gain ramp. A paused seek prepares the target while holding playback, then transitions on resume. The callback uses the latest queued request, so rapid changes may coalesce. Automatic advance waits for decoding if preparation misses the boundary, and a seek inside the final overlap can advance late after its own fade; exact timing in those cases is not guaranteed.

On this M6, offline tests checked all four album boundaries at the exact lead position, each against 2,656 independently prepared samples with zero error. They also covered pause, paused seek, a seek inside the final 100 frames, and all four near-end seeks; each of the four normal seek overlaps matched 2,656 reference frames exactly. A muted live source tap checked pause/resume, near-end seek and one automatic boundary against the same sample reference with zero error. The manual transition checks above still pass. These short tests do not establish gaplessness under all load or decoder failures.

The worker exposes decoder failure and underrun counters; a failed pending target leaves the outgoing voice in place, while exhaustion of an already active failed stream produces counted silence. An offline missing-target test removed a temporary asset symlink, confirmed the outgoing track continued, restored the link, and successfully retried; failure of an already active decoder and recovery under device load remain untested. Device/route recovery, external tracks, missing-file fallback, film clock synchronization and integration with the main player remain unimplemented in this experiment. The fixed rings bound our decoded storage, but AVFoundation's internal buffering and the synth reset's real-time cost have not been measured. Initial buffering may output silence before playback starts. The verification executables are temporary and removed after each run.

Run from the repository root with Xcode command-line tools installed:

```sh
./platform/mac-film-audio/verify.sh --offline
./platform/mac-film-audio/verify.sh --live
```

The offline test drives AVAudioEngine's manual-render mode. On this M6 it matched direct calls to the original shared synth exactly at eight positions covering the seven acts in both editions, and passed pause/resume, seek, end wrap, and mute checks. A live test started the actual device-output engine and passed estimated position progression, pause, paused seek to 150 seconds, resume, stop invalidation, and simulated engine-configuration notification and restart. One run reported a downstream latency of 1.250 ms and an approximately 20.5 ms difference between the source head and estimated presentation position. This difference is derived from two nearby software readings; it is not an acoustic measurement. The test executable is created in a temporary path and removed after each run.

## Experimental film audio coordinator

`FilmAudioCoordinator` combines `ManualSoundtrack` with a 360-second film clock on the **same** source-node callback. It starts with track 1, cycles forward `1 → 2 → 3 → 4 → 0 → 1` and backward in reverse, and follows automatic album advances. Slot 0 selects the procedural score at the current callback's film frame. A scene seek changes the film clock and rephases the procedural score but leaves a song's track position continuous. A separate explicit track-seek API exists. Pause holds the film clock while the soundtrack gain ramps down. Control and status calls belong to one thread. The coordinator now defaults to a one-shot film clock: the callback fades the mix over the last eight seconds with a smoothed gain, outputs silence and holds at the end. Optional loop mode wraps and bypasses the fade. A film replay seeks to zero, rephasing the synth while leaving a selected FLAC's song position continuous.

The coordinator is connected to the experimental film player, which remains an incomplete integration harness. Its selected slot represents the latest requested selection until a command is applied or fails; the active slot changes at the start of its crossfade. Source callbacks acknowledge seeks and selections before their sound necessarily reaches the output. Repeated switches and seeks during an existing 16 ms overlap coalesce, and a synth rephase deferred by an overlap can temporarily lag the film clock. The clock continues through a decoder underrun even if the audio callback has to output silence. The coordinator now has a clickless mute ramp that keeps transport advancing. Custom-track import is available in the experimental player; see `../mac-film-custom-audio/README.md` for supported inputs and remaining limitations. Missing-track fallback, edition controls, Windows shared-reverb parity, real route recovery, and full-film behavior remain unimplemented or unverified. The mixer may allocate/reset synth state on a callback; its cost and sustained performance under the renderer have not been measured.

`verify_coordinator.sh --offline` checks track-continuous scene seeks, real-FLAC fade samples against the source rule and 576-frame gain ramp, no fade in loop mode, one-shot end and silence for both a FLAC and synth, replay continuity, optional loop wrap, pause and paused seeks, both cycle boundaries, and 4→1 automatic selection. An earlier `--live` run muted the device output and checked progress of the film and estimated presentation clocks, song continuity across a scene seek, pause/resume, simulated engine-configuration invalidation, and restart. It predates the one-shot change and has not been repeated for it. These checks do not establish audible output, physical device-change recovery, acoustic synchronization, exact synth samples at wrap, user-visible controls or a complete film run. Both executables are temporary and removed on exit.

The coordinator's presentation map uses the callback's host timestamp and the source node's reported maximum downstream latency in the same manner as `FilmAudio` below. Each slot now also records a non-wrapping output-stream sample count, timeline and route epoch. The control-thread gate rejects backwards stream estimates, stale seek timelines and older epochs; it reports the ended state when that source segment is estimated to reach presentation. A callback loop counter identifies natural wraps even if rendering skips over the boundary; the player resets its codec, Syphon and director temporal state when that event reaches the estimate. It invalidates the estimate on engine-configuration or default-output notifications, returns unavailable while stopped, stale, offline, or when route tracking cannot be registered, and requires stop/start to re-enable it. This is a conservative software estimate rather than measured audible presentation. Route changes not represented by those notifications and device/acoustic latency remain limitations. Apple API references are listed below.

## Edition target foundation

The current player remains Family; it does not expose a Midnight switch. The coordinator and mixer now accept an internal Family/Midnight target and report requested and callback-applied generation tokens. The callback applies the target to the original procedural synths, which smooth their own edition transition. This does not prove audible timing or coherent edition selection across the film. See `../mac-film-edition/README.md`.

## Experimental source-block audio bands

`FilmAudioCoordinator.copyBandSnapshot:` exposes the latest completed source
callback's RMS, low, mid and high values plus its film-frame start, source host
timestamp when available, frame count and monotonically increasing sequence.
The opt-in player director pilot uses it only when its timeline and timing
guards pass. The source block is generally ahead of the presentation
estimate and is not synchronized to audible output. It may straddle a film
loop or seek boundary. There is no stale-age cutoff, so a caller must also
check the coordinator's presentation/device state and decide when to fall back.

The callback analyzes the pre-volume mixed voices with the Windows source's
180 Hz and 2.4 kHz one-pole filters and the same per-band RMS scales. Unpaused
analysis is independent of mute and output volume; a paused block follows the
pause gain ramp. FLAC samples use the original `.336` per-channel music
weight. The procedural synth is independently rendered by the Mac mixer at a
0.14 trim, which is reversed for analysis. That matches the shared source
synth in the sampled steady-state test, but exact Windows parity is **not**
established for overlapping synth/track transitions, separate hall/reverb
states, decoder delays or unusual clipped values. The current coordinator
supports the bundled FLACs, procedural score and experimentally imported external tracks; source band parity for imported files is not established.

One callback thread writes snapshots using lock-free atomic fields and a
sequence counter. Readers make at most three attempts and never block the audio
callback. The method returns `NO` when stopped, before the first valid block
after start, during an underrun/initial buffering block, or if a coherent read
cannot be obtained; it leaves the output unchanged in those cases. A stalled
engine can otherwise leave the last valid snapshot readable until stopped.
No allocations, audio decoding, logging or inference occur in the added band
analysis. The callback's CPU cost and long-term behavior under full renderer
load are not yet measured.

Run `./platform/mac-film-audio/verify_bands.sh` for offline checks. On this M6,
192 blocks from the original shared synth at eight film positions in both
editions matched its own Windows-source `outBands` with maximum absolute error
`2.98023224e-08`; 32 mixed FLAC blocks across all four tracks and a steady synth
section matched independent offline PCM references. An additional 64 FLAC
blocks matched the original shared Windows-source band's output exactly. The test also exercises
coherent concurrent snapshots and mute, pause and stop behavior. Existing
offline manual soundtrack and coordinator regressions pass. These checks do
not use the active output device, measure acoustic latency, establish all
crossfade/underrun behavior or prove full-film audio parity.

## Presentation estimate

For each rendered source segment, the callback records its logical timeline start, 48 kHz frame count, pause state, and the valid HAL host timestamp for that segment. The reader finds the segment covering `mach_absolute_time() - outputPresentationLatency`, then advances from that segment's timeline start by the elapsed host ticks converted to 48 kHz frames; paused segments hold their position and wrap segments restart at frame zero. `outputPresentationLatency` is Apple's reported **maximum downstream render-pipeline latency**, read after engine start. It is not a measured device or acoustic delay. The model assumes the source callback timestamp can be paired with that latency; it has not been validated against physical loopback and should be treated as an estimate. Seeks and loop transitions use the synth's crossfade, so there is no single exact audible position during the overlap.

The estimate returns unavailable when timestamps are missing or too old, the engine is stopped, or the timing map is invalid. An AVAudioEngine configuration notification or a CoreAudio default-output-device change invalidates the map; the control thread must stop and restart the engine to refresh latency before using it again. If registering the default-output listener fails, the estimate remains unavailable. The simulated-notification test checks invalidation and restart, but a real device/route change has not been tested. A latency change that arrives without either observed event, unusual device buffering, sample-rate conversion, wireless output, and acoustic delay can all reduce accuracy. This is not yet validated for A/V synchronization.

Apple API references: [AVAudioFile](https://developer.apple.com/documentation/avfaudio/avaudiofile), [AVAudioPlayerNode](https://developer.apple.com/documentation/avfaudio/avaudioplayernode), [source-node render callback and HAL timestamp](https://developer.apple.com/documentation/avfaudio/avaudiosourcenoderenderblock), [output presentation latency](https://developer.apple.com/documentation/avfaudio/avaudionode/outputpresentationlatency), [audio engine configuration changes](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/avaudioengineconfigurationchange), [AVAudioEngine and manual rendering](https://developer.apple.com/documentation/avfaudio/avaudioengine).
