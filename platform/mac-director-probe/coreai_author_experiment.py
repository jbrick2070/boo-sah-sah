#!/usr/bin/env python3
"""Author the original FP32 director MLP as an experimental Core AI asset.

Requires Python 3.11+ and coreai-core 1.0.0. The model is diagnostic, not the
film runtime. A preferred compute unit may still fall back to another device.
"""
import argparse
import hashlib
from pathlib import Path
from typing import Annotated
import xml.etree.ElementTree as ET
import numpy as np
import coreai.authoring as a

root=Path(__file__).resolve().parents[2]
p=argparse.ArgumentParser()
p.add_argument('output',type=Path,help='new temporary .aimodel directory')
args=p.parse_args()
if args.output.exists() or args.output.suffix!='.aimodel': p.error('output must be a new .aimodel path')
xml=root/'assets/models/madame_n_director.xml'
binary=root/'assets/models/madame_n_director.bin'
expected_hashes={xml:'f919bc523849191bde20812297e40c0735a7685f57525f7d03ed4c3fd8f90aaf',
                 binary:'72f7826cf0c8feaffb5b1f462f4b329cfe9be64b522c2025e44d0639c007ccf1'}
for path,digest in expected_hashes.items():
    if hashlib.sha256(path.read_bytes()).hexdigest()!=digest: raise ValueError(f'{path.name} has changed')
shapes={'w1':(16,64),'b1':(1,64),'w2':(64,32),'b2':(1,32),
        'wc':(32,5),'bc':(1,5),'wm':(32,5),'bm':(1,5)}
data=binary.read_bytes(); weights={}
for layer in ET.parse(xml).findall('./layers/layer'):
    name=layer.attrib.get('name')
    if name not in shapes: continue
    spec=layer.find('data').attrib
    shape=tuple(int(x.strip()) for x in spec['shape'].split(','))
    offset,size=int(spec['offset']),int(spec['size'])
    if (layer.attrib.get('type')!='Const' or shape!=shapes[name] or spec['element_type']!='f32'
        or size!=4*np.prod(shape) or offset<0 or offset+size>len(data)):
        raise ValueError(f'unexpected constant layout for {name}')
    weights[name]=np.frombuffer(data,dtype='<f4',count=size//4,offset=offset).reshape(shape).copy()
if set(weights)!=set(shapes): raise ValueError('missing original weights')
w=weights
module=a.Module.create()
with module:
    @a.graph
    def main(features:Annotated[a.Value,a.TensorSpec(shape=[1,1,16],dtype=np.float32)]) -> Annotated[a.Value,a.TensorSpec(shape=[1,1,10],dtype=np.float32,name='director_out')]:
        h1=a.relu(a.broadcasting_add(a.batch_matmul(features,w['w1'].reshape(1,16,64)),w['b1'].reshape(1,1,64)))
        h2=a.relu(a.broadcasting_add(a.batch_matmul(h1,w['w2'].reshape(1,64,32)),w['b2'].reshape(1,1,32)))
        probs=a.softmax(a.broadcasting_add(a.batch_matmul(h2,w['wc'].reshape(1,32,5)),w['bc'].reshape(1,1,5)),np.array(-1,np.int32))
        mood=a.sigmoid(a.broadcasting_add(a.batch_matmul(h2,w['wm'].reshape(1,32,5)),w['bm'].reshape(1,1,5)))
        return a.concat(np.array(2,np.int32),[probs,mood])
module.verify()
asset=a.AIProgram(module).save_asset(args.output)
print(f'Authored original FP32 MLP: {asset.path}; execution device not established')
