# Experimental HDR film-mesh integration

`bash platform/mac-film-integration/verify.sh /tmp/boo-film-integration.png`
builds and tests an isolated offscreen render graph on the Mac. It does not
change or replace the working Taipei preview. Temporary build files are removed
on exit; the requested PNG remains for inspection.

This graph uses the film camera and original textured city and hero meshes.
Outside the Shanghai river insert and Shenzhen act, it still uses the existing
procedural Taipei scene as the HDR background and linear ray-distance source.
During the Shanghai river insert (`82 <= t < 90`) and the Shenzhen act
(`245 <= t < 275`), it instead clears to a neutral slate placeholder and a
far distance of 1000 units. This avoids using unrelated Taipei geometry as an
occluder for either city's mesh. It is not the original city sky or an
accurate replacement for missing environment geometry. The graph copies the
background distance target. The
mesh pass loads the HDR target, depth-tests mesh triangles, rejects fragments
behind the procedural scene's ray distance, and writes surviving mesh distance
to the copied target. Bloom and the film composite then consume the combined
HDR and distance before producing the captured image.

The verifier checks the route boundaries and reads back the actual background
depth to verify the far clear in both city windows and retained Taipei foreground
depth at 48 seconds. It checks controlled near/far occlusion against the mesh
shader at 48, 86, 175, 250 and 350 seconds, compares each final image with and
without meshes, and repeats the 48-second capture. The requested image is from
250 seconds; `.microbial.png` and `.dawn.png` sidecars contain the 175- and
350-second graph, and matching `-background.png` sidecars contain mesh-disabled
reference captures. These are render-graph checks, not a Windows image comparison.

Outside those two placeholder windows, the background remains the old 60-second
procedural Taipei slice, evaluated with a different camera; it is not the
original seven-act scene. It also has
its own procedural orchid, so the output can contain overlapping flowers and
other mismatched geometry. Mesh-disabled reference captures confirm that, at
175 seconds, tall procedural Taipei blocks obscure much of the sanctuary view;
at 350 seconds, a large procedural foreground element crosses the dawn mirror.
The meshes use albedo, normal and ORMT inputs, the
original isotropic direct-GGX body and a diagnostic light, not the complete
original lighting model, transparent glass, animations or scene ray tracing. Missing
city environment geometry can no longer incorrectly hide city meshes, but it also
cannot occlude meshes that should be hidden. The
full film, actual playback, complete soundtrack behavior, HDR output and image
quality parity remain unverified. Timing from this small offscreen graph is not
a 1440p or full-film performance result.
