# Instrumented Syphon sandbox initialization

This isolated diagnostic builds the official Syphon source at pinned commit
`f4761677a45b8034a3c2069ec0f3d2553da81fba`, adds logging to a temporary copy,
and uses it only in test processes. It does not change the SDK cache, the film
player, the system, or the unmodified Syphon receiver. Source changes only
print the result of CFMessage port creation and the connection-manager start;
they preserve the existing branches and protocol.

```sh
bash platform/mac-syphon-sandbox-diagnose/verify.sh
```

This needs network access to fetch the pinned official source and the existing
stock Syphon cache. It first runs an instrumented **unsandboxed** sender against
the unmodified cached receiver and requires an exact 9,216-byte frame. It then
runs the four-case ad-hoc sandbox matrix, using the instrumented framework only
in sandboxed test processes and the stock framework in plain processes. The
inherited matrix verifies that sandboxed processes cannot read a sentinel file
outside their containers. See [evidence.txt](evidence.txt) for what this
establishes and does not establish.

On this M6 the instrumented unsandboxed sender created its CFMessage port and
reached the unchanged receiver. Under sandbox the same local port creation
returned `NULL`, the receiver object was nil, and the Syphon connection manager
returned `NO`. A sandboxed client also returned `NULL` for local and remote
CFMessage ports. `CFMessagePortCreateLocal` did not provide a reason code in
this call, so the observed difference is strong functional evidence, not a
captured kernel-level `mach-register` denial.

This explains why the sender fails before publishing and before any successful
announce. The blocked distributed retirement notification observed later occurs
in cleanup, and Apple's documented restriction on sandboxed distributed
notifications with `userInfo` presents another separate compatibility issue.
See [Apple's notification documentation](https://developer.apple.com/documentation/foundation/distributednotificationcenter/post%28name%3Aobject%3Auserinfo%3A%29)
and [CFMessagePort documentation](https://developer.apple.com/documentation/corefoundation/cfmessageport).
The official [Syphon sandbox issue](https://github.com/Syphon/Syphon-Framework/issues/10)
also reports both discovery and message-channel limitations. Fixing one alone
is not evidence that unchanged receivers work.

Apple documents app groups for IPC between cooperating processes, with identity
and provisioning constraints in its [app-group guidance](https://developer.apple.com/documentation/xcode/accessing-app-group-containers).
This might be investigated for a producer and a cooperating receiver, but it
requires appropriate signing and does not give an unchanged Syphon client a
sandbox-compatible announcement or handshake. Do not invent an entitlement,
use a non-sandboxed helper to evade restrictions, ask for a password, or claim
App Store approval. An independently documented, approved solution must prove
real unmodified receiver discovery and complete clean-frame receipt. A camera or
screen-capture feed is supplemental, not the requested Syphon texture path; see
the [compatibility research](../../docs/mac-clean-output-compatibility.md).

The diagnostic SDK checkout, derived build, test executables, and sentinel are
removed. macOS may retain a small sandbox-managed container and the matrix
prints its exact path. The local ad-hoc signature is not a distribution or
App Review result. No player was launched or changed and there is no performance
claim.
