# Experimental HDR film-mesh integration

`bash platform/mac-film-integration/verify.sh /tmp/boo-film-integration.png`
builds and tests an isolated offscreen render graph on the Mac. It does not
change or replace the working Taipei preview. Temporary build files are removed
on exit; the requested PNG remains for inspection.

This graph uses the full-film camera for both the existing procedural Taipei
scene and original textured orchid, enamel cathedral, Taipei and basin meshes. After rendering the procedural
scene to HDR color and linear ray distance, it copies the distance target. The
mesh pass loads the HDR target, depth-tests mesh triangles, rejects fragments
behind the procedural scene's ray distance, and writes surviving mesh distance
to the copied target. Bloom and the film composite then consume the combined
HDR and distance before producing the captured image.

The verifier checks a controlled near/far occluder against the mesh shader and
checks written distances, compares the final 48-second image with and without
the meshes, repeats the capture, and checks that they are omitted in the
Shenzhen act. These are render-graph checks, not a Windows image comparison.

The background remains the old 60-second procedural Taipei slice, evaluated
with a different camera; it is not the original seven-act scene. It also has
its own procedural orchid, so the output can contain overlapping flowers and
other mismatched geometry. The meshes use albedo, normal and ORMT inputs, the
original isotropic direct-GGX body and a diagnostic light, not the complete
original lighting model, transparent glass, animations or scene ray tracing. The
full film, actual playback, complete soundtrack behavior, HDR output and image
quality parity remain unverified. Timing from this small offscreen graph is not
a 1440p or full-film performance result.
