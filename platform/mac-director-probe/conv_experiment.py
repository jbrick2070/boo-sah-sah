#!/usr/bin/env python3
"""Compare 1x1 convolution encodings of the original MLP; output must be new.

Spatial replication deliberately increases redundant work and is an experiment,
not a suggested runtime default. It leaves one vector in and one result out.
"""
import argparse
from pathlib import Path
import sys
import coremltools as ct
from coremltools.converters.mil import Builder as mb
import numpy as np
import openvino as ov
import probe

p=argparse.ArgumentParser()
p.add_argument('output',type=Path,help='new temporary .mlpackage path')
p.add_argument('--spatial',type=int,choices=(1,4,8,16,32),default=1)
p.add_argument('--precision',choices=('fp16','fp32'),default='fp32')
a=p.parse_args()
if a.output.exists() or a.output.suffix != '.mlpackage': p.error('output must be a new .mlpackage')
w=probe.read_original_weights()

def filters(name):
    return np.ascontiguousarray(w[name].T.reshape(w[name].shape[1],w[name].shape[0],1,1))

@mb.program(input_specs=[mb.TensorSpec(shape=(1,16,1,1),dtype=ct.converters.mil.mil.types.fp32)])
def director(features):
    x=features if a.spatial==1 else mb.tile(x=features,reps=np.array([1,1,a.spatial,a.spatial],np.int32))
    h1=mb.relu(x=mb.conv(x=x,weight=filters('w1'),bias=w['b1'].reshape(-1)))
    h2=mb.relu(x=mb.conv(x=h1,weight=filters('w2'),bias=w['b2'].reshape(-1)))
    probs=mb.softmax(x=mb.conv(x=h2,weight=filters('wc'),bias=w['bc'].reshape(-1)),axis=1)
    mood=mb.sigmoid(x=mb.conv(x=h2,weight=filters('wm'),bias=w['bm'].reshape(-1)))
    result=mb.concat(values=[probs,mood],axis=1)
    if a.spatial!=1:
        result=mb.slice_by_index(x=result,begin=[0,0,0,0],end=[1,10,1,1])
    return mb.reshape(x=result,shape=[10],name='director_out')

model=ct.convert(director,convert_to='mlprogram',minimum_deployment_target=ct.target.macOS13,
                 compute_precision=ct.precision.FLOAT16 if a.precision=='fp16' else ct.precision.FLOAT32,
                 compute_units=ct.ComputeUnit.CPU_AND_NE)
model.save(str(a.output))
core=ov.Core()
ref=core.compile_model(core.read_model(str(probe.MODEL)),'CPU',{'INFERENCE_PRECISION_HINT':'f32'})
output=ref.output(0)
rng=np.random.default_rng(266203)
x=rng.random((128,16),dtype=np.float32)
x[:,6]=rng.integers(0,7,size=128)/6
x[:,7:10]=rng.integers(0,2,size=(128,3))
expected=np.stack([np.asarray(ref({'features':row.reshape(1,16)})[output]).reshape(10) for row in x])
actual=np.stack([np.asarray(model.predict({'features':row.reshape(1,16,1,1)})['director_out']).reshape(10) for row in x])
error=float(np.max(np.abs(actual-expected)))
mismatches=int(np.count_nonzero(actual[:,:5].argmax(axis=1)!=expected[:,:5].argmax(axis=1)))
print(f'convolution spatial={a.spatial} precision={a.precision}: max_abs_error={error:.9g} category_mismatches={mismatches}',flush=True)
if not np.isfinite(actual).all() or error>0.002 or mismatches:
    print('FAIL fidelity: exceeds original 0.002 tolerance or changes category',file=sys.stderr)
    sys.exit(1)
print('PASS sampled OpenVINO CPU FP32 fidelity; runtime compute device not established')
