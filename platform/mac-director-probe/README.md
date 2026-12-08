# Director Core ML conversion probe

This reconstructs the checked-in `madame_n_director` OpenVINO graph and its original weights as a Core ML neural network. It checks the source XML and BIN against pinned SHA-256 hashes, validates the constant shapes, saves `madame_n_director.mlmodel` here, and compares predictions from that saved model with OpenVINO's CPU execution of the original IR. The Core ML interface is a 16-element input and 10-element output (the OpenVINO interface adds a batch dimension of one).

Run with Python 3.9 and the versions in `requirements.txt`, preferably in a disposable virtual environment. From the repository root:

```sh
python3 -m venv /tmp/boo-director-probe-venv
/tmp/boo-director-probe-venv/bin/python -m pip install -r platform/mac-director-probe/requirements.txt
/tmp/boo-director-probe-venv/bin/python platform/mac-director-probe/probe.py
rm -r /tmp/boo-director-probe-venv
```

OpenVINO is asked for FP32 inference to provide a consistent numerical reference. The test includes the original Windows verification input, all-zero and all-one inputs, and 97 seeded vectors within the feature range; the act and binary flags follow the original feature contract. Both CPU-only Core ML and CPU-plus-Neural-Engine-allowed Core ML must stay within an absolute error of 0.002 per output and select the same category. This is a sampled numerical test, not proof of equivalence for every possible input. It does not exercise the director's feature building, smoothing, fallback, timing, or film integration.

On the M6, both Core ML configurations matched the FP32 OpenVINO CPU reference with maximum absolute error `6.2584877e-07` and zero category mismatches across 100 inputs. An Instruments Core ML recording produced no ANE activity rows, which alone is not conclusive. The documented `MLComputePlan` reports CPU as the preferred device for all seven visible neural-network layers when configured for CPU only, CPU plus Neural Engine, or all compute units. It lists the Neural Engine as supported, but a supported or preferred device is an anticipated plan rather than a runtime trace. Neural Engine execution is **unverified**. The 100-input wall times reported by the script include Python and Core ML call overhead and do not establish film performance.

`compute_plan.swift` inspects the documented per-layer or per-operation plan. Compile the `.mlmodel` with `xcrun coremlcompiler compile`, then compile and run `compute_plan.swift` against the resulting `.mlmodelc` directory. `program_experiment.py` can also construct a temporary ML Program with `--batch 1` or `--batch 128` and `--precision fp16` or `fp32`; pass a new `.mlpackage` path as its positional argument. These variants are experiments, not the film runtime. On this M6 the FP16 program still preferred CPU for every operation and exceeded the 0.002 fidelity tolerance: maximum errors were 0.0048317 for batch 1 and 0.0077121 for batch 128. The FP32 batch-128 variant passed with maximum error `5.96046448e-07`, but its compute plan preferred CPU and did not list ANE as supported for its operations. Batching 128 independent director inputs also changes the latency and input contract, so it is not a drop-in live-film solution.

Sources: [Core ML neural network builder](https://apple.github.io/coremltools/source/coremltools.models.neural_network.html), [Core ML allowed compute units](https://developer.apple.com/documentation/coreml/mlcomputeunits), [Xcode model performance analysis](https://developer.apple.com/documentation/coreml/analyzing-a-core-ml-model-s-performance-in-xcode).
