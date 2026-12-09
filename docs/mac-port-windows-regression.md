# Windows regression check for the Mac development branch

The 2026-12-08 test ran on the Windows iDream PC with the RTX 5080 Laptop
GPU. The Mac used direct Ethernet on `en0` with SSH bound to `10.55.0.2`
and strict host-key checking. The test built an isolated Windows source
checkout from the local `b01f460` baseline and overlaid the eight changed
Windows build inputs from Mac revision `fa1ceca`. All eight SHA-256 digests
matched the revision. The original Windows source and build directories
were left in place. The later Mac commits `cbf6e68` and `6ab3e98` only
change Mac diagnostics and evidence.

The initial MSBuild run compiled the Release binaries and passed the Results
Card, WARP benchmark protocol and cue validation. The RTX capture test
verified native 1440p, repeated frames and clean output at 82, 105, 154,
250 and 350 seconds of the Family edition. CTest did not pass. The
multi-configuration test layout looked for generated shaders beside the
executables in the `Release` subdirectory, while the build staged assets
at its root. The two UI tests ran in Windows SSH session 0. Results Dialog
could not initialize its film window, and WARP playback reported
`CreateSwapChainForHwnd failed (0x887A0022)`.

## Passing single-configuration Release retest

Rebuilt with Ninja, MSVC 19.44 and the Windows 10.0.26100 SDK. The build
used `CMAKE_BUILD_TYPE=Release`, `BASE_ONLY=ON`, `ENABLE_DXR=ON` and
`BOO_BUILD_TESTS=ON`, matching the Windows base Release profile. The generated
assets and binaries shared the same build root. The two software tests ran
under the existing Windows desktop account in session 1, using the
[interactive Task Scheduler logon mode](https://learn.microsoft.com/en-us/windows/win32/taskschd/principal-logontype).
The task had no trigger and was removed after the checks.

| Check | Observed result |
| --- | --- |
| Native Windows Release build | Passed |
| CTest `unit` | All six passed, including the shader contract test |
| CTest `software` on the interactive desktop | Both passed, including Results Dialog and WARP playback |
| CTest Results Card | Passed |
| WARP benchmark protocol | Validator passed. Its receipt had zero rendered benchmark samples |
| Cue and manifest validation | All seven cue sheets passed, including the seven-act film |
| RTX 5080 film captures | Five native 1440p samples passed repeated-frame and clean-feed checks at 82, 105, 154, 250 and 350 seconds |

The RTX capture command was
`boo_integration_tests.exe --film-captures --film-capture-seconds 82,105,154,250,350 --no-activate`
with a temporary capture directory. These samples do not establish
continuous Windows playback performance or Mac visual parity. The test
did not run Windows installer, upgrade or distribution checks.

The isolated source, build and captures were removed. The successful run
log is at `/tmp/boo-windows-wired-regression-ninja-final-fa1ceca.log`, with
SHA-256 `e39674073bf7b776f931c5c0de604ca874d0cc176db949441a5d74d106a0ec93`.

## Baked-cloth extraction retest

On 2026-12-09 the same isolated Ninja Release workflow built the source tree
`ae0eb050b9e347d7f1af6a370f4f8479b318a977` over wired SSH. The tree contains
the shared baked-cloth pose implementation and the Windows renderer changes.
All six unit checks, Results Card, WARP benchmark protocol, cue validation
and both interactive software tests passed. WARP reported zero benchmark
samples in the protocol receipt. The RTX 5080 captured eight native 1440p
frames with repeat and clean-feed checks at 20, 82, 105, 125, 154, 250, 330 and
350 seconds. The additional 20, 125 and 330 second samples cover the banner
and both canopy spans. The temporary Windows checkout, build, captures
and interactive task were removed.
[Windows Release receipt](../platform/mac-film-cloth/evidence/windows-release.txt)
