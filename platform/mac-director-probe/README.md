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

On the M6, both Core ML configurations matched the FP32 OpenVINO CPU reference with maximum absolute error `6.2584877e-07` and zero category mismatches across 100 inputs. The Core ML Instruments recording collected no ANE activity rows for this probe. Allowing CPU and Neural Engine does not establish which processor executed it; Neural Engine execution is **unverified**. Verify it with an instrumented execution or a suitable per-operation performance report before claiming ANE acceleration. The 100-input wall times reported by the script include Python and Core ML call overhead and do not establish film performance.

Sources: [Core ML neural network builder](https://apple.github.io/coremltools/source/coremltools.models.neural_network.html), [Core ML allowed compute units](https://developer.apple.com/documentation/coreml/mlcomputeunits), [Xcode model performance analysis](https://developer.apple.com/documentation/coreml/analyzing-a-core-ml-model-s-performance-in-xcode).
