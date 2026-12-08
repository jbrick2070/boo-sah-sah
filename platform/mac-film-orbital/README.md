# Orbital film cutaway

The 295–301 second orbital scene is a screen-space shot in the Windows film,
not a mesh. `orbital.metal` is generated from the original `orbitalView`, Earth,
station and helper functions in `assets/shaders/m2_mesh.hlsl`, plus a small
wrapper matching the original sky entry point and 3200-unit distance output.
The experimental graph runs it before the existing bloom and composite and
suppresses ordinary scene meshes for the cutaway. The experimental player
currently selects normal motion; reduced-motion output is checked separately
but that preference is not yet connected to the player.

To regenerate the Metal source from this checkout, generate the standalone
HLSL, compile it with a DXC build that includes SPIR-V support, and translate:

```sh
python3 platform/mac-film-orbital/generate-hlsl.py /tmp/boo-orbital.hlsl
# On a machine with SPIR-V-capable DXC, run compile-orbital.ps1 with
# -Dxc <dxc.exe> -InputHlsl <boo-orbital.hlsl> -OutputSpirv <orbital.spv>.
spirv-cross /tmp/orbital.spv --msl --output platform/mac-film-orbital/orbital.metal
```

The checked-in translation was generated from `m2_mesh.hlsl` SHA-256
`9e427b34f2282beb381f6c9aa2d70ee411734185b1e368877c8a0e5f554304c6`.
The generator deliberately fails if the source extraction markers change;
review source and regenerate if the original orbital functions change.

`bash platform/mac-film-orbital/verify.sh /tmp/boo-orbital-298.png` runs the
Metal shader offscreen at 640×360. It checks finite HDR values, original
distance output, a repeat capture, motion across the cut and the shader's
reduced-motion flag. The PNG uses a simple diagnostic tone map rather than the
film composite. `platform/mac-film-integration/verify.sh` separately checks the
cut boundaries, background distance, visible movement, and suppression of
city/hero meshes within the composite graph.

This is a source-derived shader and a successful Mac GPU test, not an image
parity finding: a Windows reference capture has not yet been compared. The rest
of the six-minute film, player display, original audio and other features still
need their own implementation and verification.
