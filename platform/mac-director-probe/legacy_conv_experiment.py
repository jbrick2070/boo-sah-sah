#!/usr/bin/env python3
"""Test an equivalent Core ML neural-network convolution representation."""
import argparse
from pathlib import Path
import sys
import coremltools as ct
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder
import numpy as np
import openvino as ov
import probe

p=argparse.ArgumentParser()
p.add_argument('output',type=Path,help='new temporary .mlmodel path')
p.add_argument('--spatial',type=int,choices=(8,12,16,20,24,32,64),default=8)
p.add_argument('--balance-seed',type=int,help='test mathematically equivalent positive channel scaling')
p.add_argument('--samples',type=int,default=128)
p.add_argument('--sample-seed',type=int,default=266203)
a=p.parse_args()
if a.output.exists() or a.output.suffix!='.mlmodel': p.error('output must be a new .mlmodel')
if not 1<=a.samples<=4096: p.error('samples must be between 1 and 4096')
w=probe.read_original_weights()
if a.balance_seed is not None:
    # ReLU(k*x)=k*ReLU(x) for k>0. Apply inverse factors to the next
    # layer so the FP32 function is unchanged apart from roundoff.
    balance=np.random.default_rng(a.balance_seed)
    s1=np.exp2(balance.uniform(-1.0,1.0,64)).astype(np.float32)
    s2=np.exp2(balance.uniform(-1.0,1.0,32)).astype(np.float32)
    w['w1']*=s1; w['b1']*=s1
    w['w2']=(w['w2']/s1[:,None])*s2; w['b2']*=s2
    w['wc']/=s2[:,None]; w['wm']/=s2[:,None]
b=NeuralNetworkBuilder([('features',datatypes.Array(16,1,1))],[('director_out',datatypes.Array(10))],disable_rank5_shape_mapping=True)
x='features'
if a.spatial>1:
    b.add_tile('tile',x,'tiled',reps=[1,a.spatial,a.spatial]); x='tiled'
def conv(name,src,dst,wkey,bkey):
    weight=w[wkey]
    b.add_convolution(name,weight.shape[0],weight.shape[1],1,1,1,1,'valid',1,
                      weight.reshape(1,1,*weight.shape),w[bkey].reshape(-1),True,input_name=src,output_name=dst)
conv('hidden_1',x,'h1','w1','b1')
b.add_activation('relu_1','RELU','h1','h1_relu')
conv('hidden_2','h1_relu','h2','w2','b2')
b.add_activation('relu_2','RELU','h2','h2_relu')
conv('category_logits','h2_relu','category_logits','wc','bc')
b.add_softmax_nd('category_probs','category_logits','category_probs',axis=0)
conv('mood_logits','h2_relu','mood_logits','wm','bm')
b.add_activation('mood','SIGMOID','mood_logits','mood')
b.add_concat_nd('concat',['category_probs','mood'],'combined',axis=0)
result='combined'
if a.spatial>1:
    b.add_slice_static('first','combined','first',[0,0,0],[10,1,1],[1,1,1],[False]*3,[False]*3)
    result='first'
b.add_reshape_static('output',result,'director_out',[10])
ct.utils.save_spec(b.spec,str(a.output))
model=ct.models.MLModel(str(a.output),compute_units=ct.ComputeUnit.CPU_AND_NE)
core=ov.Core()
ref=core.compile_model(core.read_model(str(probe.MODEL)),'CPU',{'INFERENCE_PRECISION_HINT':'f32'})
out=ref.output(0)
rng=np.random.default_rng(a.sample_seed)
x=rng.random((a.samples,16),dtype=np.float32)
x[:,6]=rng.integers(0,7,size=a.samples)/6
x[:,7:10]=rng.integers(0,2,size=(a.samples,3))
expected=np.stack([np.asarray(ref({'features':row.reshape(1,16)})[out]).reshape(10) for row in x])
actual=np.stack([np.asarray(model.predict({'features':row.reshape(16,1,1)})['director_out']).reshape(10) for row in x])
error=float(np.max(np.abs(actual-expected)))
mismatch=int(np.count_nonzero(actual[:,:5].argmax(axis=1)!=expected[:,:5].argmax(axis=1)))
print(f'legacy convolution spatial={a.spatial} balance_seed={a.balance_seed} samples={a.samples} sample_seed={a.sample_seed}: max_abs_error={error:.9g} category_mismatches={mismatch}',flush=True)
if not np.isfinite(actual).all() or error>.002 or mismatch:
    print('FAIL fidelity: exceeds original 0.002 tolerance or changes category',file=sys.stderr)
    sys.exit(1)
print('PASS sampled OpenVINO CPU FP32 fidelity; runtime compute device not established')
