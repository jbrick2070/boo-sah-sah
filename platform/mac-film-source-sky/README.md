# Original and extracted Shenzhen sky comparison

This isolated GPU test compares the already converted original `VSSky`/`PSSky` to the graph's `PSShenzhenSky` at 245, 250, 260 and 274 seconds. It feeds each the same source-derived Scene constants, authored camera and 640×360 viewport, and supplies a constant 0.5 tensor to the original to match the extracted sky's neutral assumption. It checks linear RGBA16F color, finite values and the 3200-unit distance; it also probes original shader tensor values 0 and 1. Both passes use synthetic neutral auxiliary textures. There is no Windows GPU run or playback claim here.

```sh
bash platform/mac-film-source-sky/compare.sh <validated-shader-build>
```

On the M6, neutral original-vs-extracted HDR RGB MAE was 0.00000021–0.00000050; maximum channel error was 0.00195. Original tensor 0 versus 1 changed mean HDR RGB by 0.00036–0.00055. These fixture-specific results suggest the existing neutral-tensor Shenzhen sky itself is a small contributor to the 250-second difference. They do not establish full-film parity, dynamic tensor equivalence, or source correspondence of an arbitrary supplied prebuilt library. The caller should retain the shader batch's original provenance and hashes.
