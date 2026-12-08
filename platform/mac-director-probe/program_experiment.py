#!/usr/bin/env python3
"""Experimental ML Program reconstruction; output path must be a new .mlpackage."""
import argparse
from pathlib import Path
import sys

import coremltools as ct
from coremltools.converters.mil import Builder as mb
import numpy as np
import openvino as ov

import probe

p = argparse.ArgumentParser()
p.add_argument('output', type=Path, help='new temporary .mlpackage path')
p.add_argument('--batch', type=int, choices=(1, 128), default=1)
p.add_argument('--precision', choices=('fp16', 'fp32'), default='fp16')
a = p.parse_args()
if a.output.exists() or a.output.suffix != '.mlpackage':
    p.error('output must be a new .mlpackage path')
w = probe.read_original_weights()

@mb.program(input_specs=[mb.TensorSpec(shape=(a.batch, 16), dtype=ct.converters.mil.mil.types.fp32)])
def director(features):
    h1 = mb.relu(x=mb.linear(x=features, weight=w['w1'].T, bias=w['b1'].reshape(-1)))
    h2 = mb.relu(x=mb.linear(x=h1, weight=w['w2'].T, bias=w['b2'].reshape(-1)))
    probs = mb.softmax(x=mb.linear(x=h2, weight=w['wc'].T, bias=w['bc'].reshape(-1)), axis=1)
    mood = mb.sigmoid(x=mb.linear(x=h2, weight=w['wm'].T, bias=w['bm'].reshape(-1)))
    return mb.concat(values=[probs, mood], axis=1, name='director_out')

model = ct.convert(director, convert_to='mlprogram', minimum_deployment_target=ct.target.macOS13,
                   compute_precision=ct.precision.FLOAT16 if a.precision == 'fp16' else ct.precision.FLOAT32,
                   compute_units=ct.ComputeUnit.CPU_AND_NE)
model.save(str(a.output))
core = ov.Core()
reference = core.compile_model(core.read_model(str(probe.MODEL)), 'CPU', {'INFERENCE_PRECISION_HINT': 'f32'})
output = reference.output(0)
rng = np.random.default_rng(266203)
x = rng.random((128, 16), dtype=np.float32)
x[:, 6] = rng.integers(0, 7, size=128) / 6
x[:, 7:10] = rng.integers(0, 2, size=(128, 3))
expected = np.stack([np.asarray(reference({'features': row.reshape(1, 16)})[output]).reshape(10) for row in x])
if a.batch == 128:
    actual = np.asarray(model.predict({'features': x})['director_out']).reshape(128, 10)
else:
    actual = np.stack([np.asarray(model.predict({'features': row.reshape(1, 16)})['director_out']).reshape(10) for row in x])
error = float(np.max(np.abs(actual - expected)))
mismatches = int(np.count_nonzero(actual[:, :5].argmax(axis=1) != expected[:, :5].argmax(axis=1)))
print(f'batch {a.batch}, {a.precision}: max error {error:.9g}; category mismatches {mismatches}')
if not np.isfinite(actual).all() or error > .002 or mismatches:
    print('FAIL: output exceeds fidelity tolerance', file=sys.stderr)
    sys.exit(1)
print('PASS: fidelity against original OpenVINO CPU FP32')
