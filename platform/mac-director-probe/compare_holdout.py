#!/usr/bin/env python3
"""Strict sampled fidelity comparison for packed Core AI director output."""
import argparse
import numpy as np

p=argparse.ArgumentParser()
p.add_argument('expected')
p.add_argument('actual')
a=p.parse_args()
expected=np.fromfile(a.expected,dtype='<f4')
actual=np.fromfile(a.actual,dtype='<f4')
if expected.size==0 or expected.size%10 or actual.size!=expected.size:
    raise SystemExit('FAIL: invalid or mismatched vector count')
expected=expected.reshape(-1,10); actual=actual.reshape(-1,10)
error=float(np.max(np.abs(actual-expected)))
mismatches=int(np.count_nonzero(actual[:,:5].argmax(axis=1)!=expected[:,:5].argmax(axis=1)))
print(f'{len(actual)} vectors: max_abs_error={error:.9g}, category_mismatches={mismatches}')
if not np.isfinite(actual).all() or error>0.002 or mismatches:
    raise SystemExit('FAIL: sampled output exceeds the existing fidelity gate')
print('PASS: sampled fidelity only; actual compute device is not established')
