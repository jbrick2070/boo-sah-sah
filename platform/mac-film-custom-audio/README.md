# Experimental custom soundtrack import

The experimental Mac player has **Playback → Open Custom Soundtrack…**
(Command-O). A selected local file is checked asynchronously, then queued as
slot 5. The existing bundled FLACs and procedural score remain selectable.
The source soundtrack's next/previous behavior is retained, including returning
from a custom track to track 1. The current custom track loops, and film seeks
leave its position continuous. If validation or preparation fails, the
previous track stays active; a newer import or a manual track selection cancels
an older validation request. The current custom filename is shown in the track
selector after the switch is acknowledged. File selection and the subsequent
audible result have not been tested in a live player window.

The worker uses `AVAudioFile` and `AVAudioConverter` to stream into the existing
bounded two-voice ring buffers. It does not create a full-file PCM copy or
write a converted file. The audio callback does not open or decode files and
takes no URL mutex. A lock-free command/length descriptor identifies the
candidate; a worker resolves and retains its URL, rejecting stale generations.
The previous voice and its decoder remain usable while a replacement prepares.
Imported tracks use the same 16 ms raised-cosine voice crossfade, pause/mute,
film-end envelope and band-analysis path as existing tracks. Decoder errors and
underruns remain visible in the status line.

This initial implementation accepts readable mono/stereo audio at 8–384 kHz,
with a converted duration of at least 6,000 and fewer than 268,435,456 samples
at 48 kHz. Actual file support depends on macOS codecs. Offline fixtures here
cover 44.1 kHz mono WAV, 48 kHz stereo WAV, AAC/M4A, FLAC and MP3. The user
must keep the selected file accessible; the player does not copy it or retain a
security-scoped bookmark across launches. There is no drag-and-drop, persistence,
multichannel downmix or Windows shared-reverb parity. Validation checks only
the initial decoded portion; later file removal or corruption can make the
active stream output counted silence. A custom-track seek maps 48 kHz time to
the nearest input frame and resets the converter; sample-exact resampler phase
and gapless loop fidelity have not been established. Sustained callback and
decoder performance, acoustic synchronization and real-device playback remain
unverified.

Run without opening a player or using the output device:

```sh
bash platform/mac-film-custom-audio/verify.sh
bash platform/mac-film-audio/verify_coordinator.sh --offline
bash platform/mac-film-audio/verify_manual_soundtrack.sh
bash platform/mac-film-audio/verify_bands.sh
bash platform/mac-film-transport/verify.sh
bash platform/mac-film-playback-audit/verify.sh
```

The custom test creates short fixtures only in a temporary directory, removes
them on exit, and checks decoding, bounded output, EOF and seek, 100,000
concurrent descriptor replacements, retained URL lifetime, stale-request
rejection, mixer output, crossfade selection, looping, silent pause, film seek
continuity, failed replacement and previous-track recovery. It also checks
asynchronous validation, selection, cancellation and source cycling. MP3
fixture generation uses `ffmpeg` when available and otherwise reports a skip;
AAC/M4A and FLAC fixtures use macOS `afconvert`. These checks do not prove
live playback or fidelity across every supported file format.

Apple API references: [AVAudioFile](https://developer.apple.com/documentation/avfaudio/avaudiofile),
[AVAudioConverter conversion](https://developer.apple.com/documentation/avfaudio/avaudioconverter/convert%28to%3Aerror%3Awithinputfrom%3A%29?language=objc), and
[Apple sample-rate conversion technote](https://developer.apple.com/documentation/technotes/tn3136-avaudioconverter-performing-sample-rate-conversions).
