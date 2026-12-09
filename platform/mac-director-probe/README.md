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

## Additional Neural Engine investigation

These are isolated experiments, not player changes or release defaults. The
existing fidelity gate remains **maximum absolute error 0.002 per output and
zero category mismatches**. A device listed as supported or preferred is not
itself a runtime execution trace.

`conv_experiment.py` expresses the original MLP as four mathematically
equivalent 1×1 convolutions in an ML Program. On this M6, FP32 variants with
1×1 and 8×8 replicated spatial work passed 128 sampled inputs (maximum errors
`4.7684e-7` and `6.2585e-7`) but MLComputePlan preferred CPU. FP16 variants
with 8×8 and 32×32 replication still preferred CPU and failed the fidelity gate
with maximum error `0.007468`, despite zero category mismatches.

`legacy_conv_experiment.py` tests Core ML's neural-network representation of
the same convolution graph. Its 8×8, 12×12, 16×16 and 20×20 variants selected
CPU in the plan and passed the 128-vector sample. The 24×24 and 32×32 variants
had MLComputePlan prefer Neural Engine for all ten visible layers with
CPU-and-NE allowed, but the 24×24 unbalanced output failed the gate with
maximum error `0.0031783` on 128 inputs. A single live input is replicated
576 times in the 24×24 graph, so this is deliberately redundant work, not a
proposed default. Two positive channel-rescaling trials passed that initial
sample, but on an independent 1,024-vector holdout both reached maximum error
`0.0053654`; one also changed a category. These rescalings preserve the
mathematical ReLU network apart from floating-point rounding, but the candidates
do **not** meet the existing fidelity gate.

An Instruments run launched `profile_model.swift` on the unbalanced 24×24
candidate with CPU-and-NE allowed. The runner reported 25,904 diagnostic
predictions; the Neural Engine instrument recorded 38,931 system-wide hardware
intervals during the run. The exported hardware table did not identify a
process, and the targeted Core ML model-activity table was empty. This is
correlated system-wide activity, **not conclusive proof** that this particular
model ran on ANE. The temporary trace and raw system data were deleted after
the count was recorded. It was captured while other applications were running;
it is not a performance measurement.

`coreai_author_experiment.py` builds the original unpadded FP32 graph using
the macOS 27 Core AI authoring API, after checking the original XML/BIN hashes.
`coreai_runtime_probe.swift` loads it through the system Swift runtime and
compares packed results with the OpenVINO CPU FP32 reference. On this M6,
Xcode 27.2 / macOS 27.2.1 and `coreai-core==1.0.0`, the CPU-only configuration
matched an independent 1,024-vector holdout within `1.49012e-6`; the
Neural-Engine-preferred configuration matched within `1.31131e-6`. Neither
changed the selected category. The preferred configuration still allowed CPU
and GPU, as documented by [Apple's specialization options](https://developer.apple.com/documentation/coreai/specializationoptions/preferredcomputeunitkind).
A separate Core AI Instruments trace captured 3,079 target profile rows but
**zero ANE hardware interval rows**; the runtime also emitted repeated
non-encoding-activity warnings under instrumentation. These results do not
establish Neural Engine execution. The local Python Core AI runtime reported
CPU-only availability on this machine, whereas system Swift reported CPU,
GPU and Neural Engine; the experiment uses Python only for authoring and
system Swift for the reported runtime comparisons. Apple recommends using
[Instruments to correlate model and hardware activity](https://developer.apple.com/documentation/coreai/analyzing-model-runtime-performance-with-instruments).

To repeat the Core AI fidelity check, create temporary Python environments: one
with this directory's `requirements.txt`, and a separate Python 3.11 or newer
environment with `coreai-core==1.0.0`. Then run:

```sh
COREML_PYTHON=/path/to/reference-venv/bin/python \
COREAI_PYTHON=/path/to/coreai-venv/bin/python \
  ./platform/mac-director-probe/verify_coreai.sh
```

The script authors its model, compiles the Swift runner and removes all of its
temporary outputs. It does not prove actual ANE execution or performance. The
next useful step is a process-attributed Core AI hardware trace and an
accuracy-preserving ANE representation; until both exist, retain the current
Core ML/scripted fallback and report the execution device as unverified.
