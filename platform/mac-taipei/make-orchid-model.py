"""Regenerate OrchidDecoder.mlmodel with coremltools 9.0 and numpy 2.3.5.

Use the original BNRL v1 texture MLP from tools/train_neural_weights.py.
A 1x1 convolution evaluates each affine layer independently at all 512² texels.
No training or reference pixels enter the model.
"""
from hashlib import sha256
from pathlib import Path

import numpy as np
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder

HERE = Path(__file__).resolve().parent
SOURCE = HERE.parent.parent / "assets/neural/neural_networks.bin"
SOURCE_SHA256 = "c616aa333f6f14a82a04d8650d57ec0ecdd49675b9bc2efba27668c3195df998"


def main():
    data = SOURCE.read_bytes()
    if sha256(data).hexdigest() != SOURCE_SHA256:
        raise ValueError("Unexpected neural_networks.bin. Check the BNRL layout before regenerating.")
    # Skip the 40-byte header and the identically sized shading network.
    parameters = np.frombuffer(data, dtype="<f4", count=1699, offset=40 + 1699 * 4)
    builder = NeuralNetworkBuilder(
        [("features", datatypes.Array(16, 512, 512))],
        [("rgb", datatypes.Array(3, 512, 512))],
        use_float_arraytype=True,
    )
    source = "features"
    for i, (inputs, outputs) in enumerate([(16, 32), (32, 32), (32, 3)], 1):
        n = inputs * outputs
        # BNRL stores output-major weights. The builder accepts [H, W, in, out].
        weights = parameters[:n].reshape(outputs, inputs).T[None, None, :, :]
        bias = parameters[n:n + outputs]
        parameters = parameters[n + outputs:]
        target = "rgb" if i == 3 else f"linear{i}"
        builder.add_convolution(
            name=f"orchid{i}", kernel_channels=inputs, output_channels=outputs,
            height=1, width=1, stride_height=1, stride_width=1, border_mode="valid",
            groups=1, W=weights, b=bias, has_bias=True, input_name=source, output_name=target,
        )
        if i < 3:
            source = f"relu{i}"
            builder.add_activation(name=source, non_linearity="RELU", input_name=target, output_name=source)
    assert parameters.size == 0
    model = builder.spec.SerializeToString(deterministic=True)
    (HERE / "OrchidDecoder.mlmodel").write_bytes(model)
    print(sha256(model).hexdigest(), " OrchidDecoder.mlmodel")


if __name__ == "__main__":
    main()
