# macOS hardware H.264 round-trip probe

Run `./platform/mac-codec-probe/run.sh` from the repository root. The script compiles to a temporary executable and removes it on exit. It needs Xcode command-line tools and the macOS VideoToolbox frameworks.

The probe requires hardware encoding and hardware decoding independently, confirms each session's hardware property, encodes 16 generated 640×360 NV12 video-range frames at 60 fps and a nominal 8 Mbps, and decodes every compressed sample. It pairs decoded frames with inputs by presentation timestamp and reports PSNR over the Y plane and the interleaved CbCr plane using an 8-bit peak of 255. It fails on missing, dropped or duplicated frames, an API error, an unavailable hardware session, an unexpected pixel format, or either plane measuring below 30 dB. The threshold can be changed with `--minimum-psnr`, which also permits checking the failure path.

The printed batch wall times include input creation for encoding, and CPU pixel comparison for decoding; they are not playback frame times or per-frame codec latency. This synthetic probe does not establish movie image quality, GPU texture interop, live film integration, or long-running codec stability.

Apple API references: [requiring hardware encoding](https://developer.apple.com/documentation/videotoolbox/kvtvideoencoderspecification_requirehardwareacceleratedvideoencoder), [requiring hardware decoding](https://developer.apple.com/documentation/videotoolbox/kvtvideodecoderspecification_requirehardwareacceleratedvideodecoder), and [decoder hardware status](https://developer.apple.com/documentation/videotoolbox/kvtdecompressionpropertykey_usinghardwareacceleratedvideodecoder).
