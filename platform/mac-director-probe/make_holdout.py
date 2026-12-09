#!/usr/bin/env python3
"""Produce reproducible OpenVINO FP32 input/output vectors for Core AI tests."""
import argparse
import numpy as np
import openvino as ov
import probe

p=argparse.ArgumentParser()
p.add_argument('inputs')
p.add_argument('outputs')
p.add_argument('--count',type=int,default=1024)
p.add_argument('--seed',type=int,default=917351)
a=p.parse_args()
if not 1<=a.count<=4096: p.error('count must be between 1 and 4096')
probe.read_original_weights()  # Verify the checked-in XML and BIN hashes.
rng=np.random.default_rng(a.seed)
x=rng.random((a.count,16),dtype=np.float32)
x[:,6]=rng.integers(0,7,size=a.count)/6
x[:,7:10]=rng.integers(0,2,size=(a.count,3))
core=ov.Core()
ref=core.compile_model(core.read_model(str(probe.MODEL)),'CPU',{'INFERENCE_PRECISION_HINT':'f32'})
out=ref.output(0)
y=np.stack([np.asarray(ref({'features':row.reshape(1,16)})[out]).reshape(10) for row in x])
x.astype('<f4').tofile(a.inputs); y.astype('<f4').tofile(a.outputs)
print(f'Generated {a.count} OpenVINO CPU FP32 reference vectors using seed {a.seed}')
