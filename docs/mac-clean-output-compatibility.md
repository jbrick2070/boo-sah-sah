# Clean output and third-party receivers on the Mac

Research note, 8 December 2026. **The requirement remains a clean source
texture and working Syphon output.** No App Store-compatible Syphon or OBS
receipt has yet been demonstrated. The current unsandboxed player path and its
feature must remain available while the sandbox issue is investigated. The
options below add receiver formats or research paths; they are not evidence of
Syphon compatibility, replacement of the clean texture, or approval by Apple.

## Established starting point

- The experimental Syphon path publishes the film's BGRA canvas before the
  codec view and AppKit controls. The standalone unsandboxed Syphon graph probe
  compared every pixel in an official cross-process client; actual player/OBS,
  HDR and sustained delivery remain unverified. See
  [`platform/mac-syphon-graph`](../platform/mac-syphon-graph/README.md).
- A [locally signed sandbox matrix](../platform/mac-syphon-sandbox/evidence.txt)
  showed that the cached Syphon sender failed to initialize when sandboxed. A
  sandboxed receiver discovered an unsandboxed sender but did not obtain a
  matching test frame. The sandbox was confirmed by a separate file-denial
  check. This is a reproducible local blocker, not an App Store review ruling.
- The existing [private XPC/IOSurface handoff](../platform/mac-clean-output/README.md)
  has verified pre-codec byte identity to the project's bundled example
  service. It is not integrated in the player, and a private bundled XPC service
  does not make an ordinary third-party Syphon/OBS client able to discover it.
  Apple documents sharing IOSurfaces with an app's private XPC service in its
  [XPC guide](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingXPCServices.html).

## Paths to investigate

### 1. Preserve Syphon interoperability — primary requirement

The [pinned server source](https://github.com/Syphon/Syphon-Framework/blob/f4761677a45b8034a3c2069ec0f3d2553da81fba/SyphonServerBase.m)
uses distributed notifications for presence, and its
[connection manager](https://github.com/Syphon/Syphon-Framework/blob/f4761677a45b8034a3c2069ec0f3d2553da81fba/SyphonServerConnectionManager.m)
uses CFMessage-based connections and surface identifiers. A blocked retire
notification was observed during cleanup, **after** sender initialization had
already failed; the initial denial is not yet proven. The old
[upstream sandbox issue](https://github.com/Syphon/Syphon-Framework/issues/10)
identifies both discovery and messaging as concerns.

An [instrumented pinned-source diagnostic](../platform/mac-syphon-sandbox-diagnose/)
now finds `CFMessagePortCreateLocal` returning NULL inside the sandbox before
the connection manager can start; an unsandboxed instrumented sender creates
the port and reaches an unmodified receiver. A sandboxed receiver likewise
failed local and remote CFMessage port creation. No detailed OS denial reason
was returned, and the separate notification restriction still applies. Next,
investigate a documented compatible handshake and frame-transfer design. Query current Apple-documented sandbox mechanisms and
upstream protocol changes; evaluate any permitted implementation against an
**unmodified** official Syphon client and OBS Syphon receiver. A new protocol
that requires a modified receiver is a different feature. App-private XPC,
team-only app groups, a non-sandboxed child, or merely announcing an IOSurface
ID do not by themselves prove interoperability or store acceptance. Do not
bypass sandbox protections or rely on an unapproved entitlement. Keep a direct
Mac build's existing Syphon path while testing an App Store build separately.

Apple's archived [temporary-exception reference](https://developer.apple.com/library/archive/documentation/Miscellaneous/Reference/EntitlementKeyReference/Chapters/AppSandboxTemporaryExceptionEntitlements.html)
describes named global Mach registration and lookup exceptions, subject to an
issue report and App Store Connect disclosure. Apple's later
[developer-support guidance](https://developer.apple.com/forums/thread/808940)
recommends app-group-scoped names for sandboxed Mac App Store apps instead of
relying on these exceptions. Neither source establishes that an exception would
be accepted for this product. Moreover, the pinned Syphon protocol generates
per-server and per-client UUID names and [sends server descriptions as distributed
notification `userInfo`](https://github.com/Syphon/Syphon-Framework/blob/f4761677a45b8034a3c2069ec0f3d2553da81fba/SyphonServerBase.m#L320-L334);
the unchanged [server directory reads that dictionary](https://github.com/Syphon/Syphon-Framework/blob/f4761677a45b8034a3c2069ec0f3d2553da81fba/SyphonServerDirectory.m#L210-L216).
[Apple explicitly disallows that dictionary from a sandboxed sender](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox).
Permitting a named Mach registration alone therefore would not establish the
unchanged client's discovery or end-to-end frame delivery. App-group naming
would require compatible participants and appropriate signing. No temporary
exception or entitlement has been added or tested, and neither Apple review
acceptance nor an absolute impossibility of all future Syphon approaches is
asserted.

Until an unmodified receiver test proves otherwise, the concrete distribution
plan is to retain the existing Syphon output in the directly distributed Mac
build and expose a truthful unavailable status for it in any sandboxed store
candidate. A separately tested supplemental output may be offered there, but
must be named for its actual transport and cannot be described as Syphon or as
shared-texture compatibility. Both builds still need their own signing,
licensing, clean-frame and real-receiver verification.

### 2. Core Media I/O virtual camera — supplemental video feed

Apple documents a [sandboxed camera extension packaged with an app, including
App Store distribution](https://developer.apple.com/documentation/coremediaio/creating-a-camera-extension-with-core-media-i-o).
It can expose a software video device to AVFoundation; OBS documents a macOS
[Video Capture Device source](https://obsproject.com/kb/video-capture-sources/).
This is a plausible broadly compatible receiver path, **not a Syphon texture
or proof of OBS receipt**. Apple documents CMIO source streams to clients and
sink streams supplied through the Core Media I/O C API in its
[camera-extension session](https://developer.apple.com/videos/play/wwdc2022/10022/).
The host and extension require sandbox, app-group and system-extension setup;
Apple says activation needs an app in `/Applications` and explicit administrator
approval. This research does not install, activate, sign with credentials, or
ask for a password.

A future isolated prototype can feed the already-selected pre-codec clean canvas
into a bounded pool of Metal-compatible `CVPixelBuffer`s, using
[CVMetalTextureCache](https://developer.apple.com/documentation/corevideo/cvmetaltexturecache-q3j)
where supported, and hand completed sample buffers through a CMIO sink/source.
Retain each buffer and texture until GPU and receiver use end; never wait for a
slow receiver on the render callback. This design is a proposal: the supported
formats, buffer ownership, extra copies, alpha/HDR, color, timing, and combined
host-to-extension-to-OBS path need measurement. Camera output is video only
unless a separately documented audio path is added. Consent, extension life
cycle and a visible explanation of the output are required.

### 3. Separate clean window captured by OBS — supplemental fallback

[OBS macOS Screen Capture](https://obsproject.com/kb/macos-screen-capture-source)
uses ScreenCaptureKit and offers a selected-window source. A separate optional
window showing only the pre-codec clean canvas could make the feed capturable
without embedding a network SDK or modifying OBS. OBS, as the capturing app,
needs the relevant screen-recording permission; see its
[permissions guide](https://obsproject.com/kb/macos-permissions-guide). The
source app need not request screen-recording permission merely to display its
own window. `/Applications/OBS.app` is present on this Mac, but it was not
launched or tested in this research.

This supplies window pixels, not the original shared Metal texture. Window
visibility, minimized/fullscreen behavior, cursor inclusion, scaling, color,
HDR, privacy and presentation delay are unverified. A purpose-built clean
window must be independently checked to exclude actual controls, captions and
codec output; capture of the ordinary film window does not prove this. Screen
capture can be disabled by the user and must fail gracefully. It remains a
supplement to, not a replacement claim for, Syphon.

### 4. NDI/network delivery — investigate separately

The [NDI sender SDK](https://docs.ndi.video/all/developing-with-ndi/sdk/ndi-send)
documents asynchronous video sending. [DistroAV](https://github.com/DistroAV/DistroAV)
documents an OBS NDI receiver plugin, with its own runtime and version
requirements. This is network A/V rather than direct Syphon/IOSurface sharing;
compression, color, frame lifetime, privacy, external dependencies, bandwidth,
latency, licensing and distribution terms require review. The base async API
may wait for previous buffer use on a later send, so avoid calling it directly
on the render thread. No SDK, plugin or runtime has been installed or tested.

A sandboxed network experiment needs the appropriate network entitlements and
user consent for applicable local-network operations; Apple’s
[network entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client)
and [local-network privacy note](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
explain these are separate from transport functionality. Test locally first;
any PC-to-Mac transfer must use the user's direct Ethernet link, never Wi-Fi SSH
or another Mac. Do not expose a network stream without an explicit user action.

## Next verification gates

1. Run no additional capture during another agent's timing window. Build a
   small separately signed sandbox test and test unmodified Syphon receiver
   compatibility first; capture precise denial and protocol phase, including
   no-client, disconnect, resize and seek. Only call it working after a real
   receiver verifies the intended frame contents.
2. In parallel, prepare an isolated clean-window or CMIO prototype without
   changing the existing Syphon path. Any system-extension installation,
   signing authorization, OS permission, and interactive OBS test are separate
   future actions; none were performed here.
3. For each path compare marked clean source, codec-on presentation and actual
   UI/caption overlays against receiver frames; test alpha/color/HDR metadata,
   resolution, visibility, resize, seek, slow clients and failures. Include
   frame generation/sequence IDs and wait for completed commands before reuse.
4. Measure end-to-end age, drops, CPU/GPU load and 1440p/60 fps behavior on the
   M6 with uncontended playback. Treat pixel-perfectness appropriately for
   color-managed or compressed video; report the difference from direct shared
   texture access. Keep effects and quality intact.
5. Verify store-signing, entitlements, extension review and third-party licensing
   independently; marketing and technology status must describe actual receiver
   evidence and clearly separate each output. No publishing or App Store Connect
   changes are authorized by this research.
