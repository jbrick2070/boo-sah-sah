# Syphon and the macOS App Sandbox

This isolated local probe tests the Syphon framework cached for the experimental player,
whose local revision marker identifies `f4761677a45b8034a3c2069ec0f3d2553da81fba`. The marker is not a cryptographic source-to-binary proof. It
creates temporary ad-hoc signed app bundles with and without the
`com.apple.security.app-sandbox` entitlement. Each process attempts to read a
random sentinel file under the user's Library, outside its container: plain
processes must succeed and sandboxed processes must receive `EPERM` or
`EACCES`. This validates that confinement is actually enforced, in addition
to checking the signed entitlement. The test uses the official Metal Syphon
sender/client and a 64×36 BGRA pattern; the receiver must compare all 9,216
bytes. It never starts the film player or makes a store submission.

```sh
bash platform/mac-syphon-sandbox/verify.sh
```

The script uses the existing small, pinned Syphon framework cache created by
the player build and requires Xcode command-line tools. It makes no network
request and removes its temporary apps, framework copies and sentinel. macOS
may retain the unique sandbox-managed container under `~/Library/Containers`;
the script reports its path. Do not remove an unrelated container. A successful
script exit means the positive control and confinement checks passed and the
four interoperability cases were measured; inspect each case for whether a
frame was received. It does **not** mean sandboxed Syphon succeeded.

On the M6, [the measured result](evidence.txt) is a blocker for the pinned
framework: the sandboxed sender failed to initialize, and the sandboxed
receiver did not obtain a matching frame from an unsandboxed sender. The
retirement notification logged as sandbox-blocked occurred during cleanup
following failed sender initialization; it is not proof of the initial cause.
The pinned [server initialization](https://github.com/Syphon/Syphon-Framework/blob/f4761677a45b8034a3c2069ec0f3d2553da81fba/SyphonServerBase.m)
uses a [CFMessage-based connection manager](https://github.com/Syphon/Syphon-Framework/blob/f4761677a45b8034a3c2069ec0f3d2553da81fba/SyphonServerConnectionManager.m)
and distributed notifications. Those source details and the still-open
[upstream sandbox issue](https://github.com/Syphon/Syphon-Framework/issues/10)
provide useful leads, but do not alone identify the current denial.

Investigate a supported sandbox-compatible discovery and surface transport with
real third-party Syphon clients and Apple review requirements. An app-private
[XPC service](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/CreatingXPCServices.html)
can exchange IOSurfaces with its containing app, but does not itself establish
compatibility with arbitrary external Syphon clients. Do not assume a private
helper, temporary exception, or replacing the transport solves the review or
interoperability problem. Preserve the current player behavior while that
choice remains unresolved. This is an ad-hoc local sandbox test, not a
Mac App Store distribution signature, approval, full-graph test, live player
test, or performance measurement.
