#!/usr/bin/env python3
"""Reconstruct the checked-in OpenVINO director as Core ML and compare inference."""
import hashlib
import json
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path

import coremltools as ct
from coremltools.models import datatypes
from coremltools.models.neural_network import NeuralNetworkBuilder
import numpy as np
import openvino as ov

ROOT = Path(__file__).resolve().parents[2]
MODEL = ROOT / 'assets/models/madame_n_director.xml'
WEIGHTS = ROOT / 'assets/models/madame_n_director.bin'
META = ROOT / 'assets/models/madame_n_metadata.json'
CONVERTED = Path(__file__).resolve().parent / 'madame_n_director.mlmodel'
SOURCE_HASHES = {
    'xml_sha256': 'f919bc523849191bde20812297e40c0735a7685f57525f7d03ed4c3fd8f90aaf',
    'bin_sha256': '72f7826cf0c8feaffb5b1f462f4b329cfe9be64b522c2025e44d0639c007ccf1',
}
EXPECTED = {
    'w1': (16, 64), 'b1': (1, 64), 'w2': (64, 32), 'b2': (1, 32),
    'wc': (32, 5), 'bc': (1, 5), 'wm': (32, 5), 'bm': (1, 5),
}


def read_original_weights():
    metadata = json.loads(META.read_text())
    for path, key in ((MODEL, 'xml_sha256'), (WEIGHTS, 'bin_sha256')):
        actual = hashlib.sha256(path.read_bytes()).hexdigest()
        if actual != SOURCE_HASHES[key] or actual != metadata[key]:
            raise ValueError(f'{path.name} does not match the checked-in model metadata: {actual}')
    xml = ET.parse(MODEL)
    data = WEIGHTS.read_bytes()
    result = {}
    for layer in xml.findall('./layers/layer'):
        name = layer.attrib.get('name')
        if name not in EXPECTED:
            continue
        if layer.attrib.get('type') != 'Const':
            raise ValueError(f'{name} is not a Const layer')
        spec = layer.find('data').attrib
        shape = tuple(int(x.strip()) for x in spec['shape'].split(','))
        offset, size = int(spec['offset']), int(spec['size'])
        if shape != EXPECTED[name] or spec['element_type'] != 'f32' or size != 4 * np.prod(shape) or offset < 0 or offset + size > len(data):
            raise ValueError(f'unexpected original constant layout for {name}')
        result[name] = np.frombuffer(data, dtype='<f4', count=size // 4, offset=offset).reshape(shape).copy()
    if set(result) != set(EXPECTED):
        raise ValueError(f'missing original weights: {set(EXPECTED) - set(result)}')
    return result


def build_model(w):
    # The verified XML is an MLP, with each OpenVINO MatMul laid out [input, output].
    # Core ML inner-product layers expect [output, input].
    b = NeuralNetworkBuilder([('features', datatypes.Array(16))], [('director_out', datatypes.Array(10))], disable_rank5_shape_mapping=True)
    def dense(name, source, result, wk, bk):
        weights = w[wk]
        b.add_inner_product(name=name, W=weights.T, b=w[bk].reshape(-1), input_channels=weights.shape[0],
                            output_channels=weights.shape[1], has_bias=True, input_name=source, output_name=result)
    dense('hidden_1', 'features', 'h1', 'w1', 'b1')
    b.add_activation('relu_1', 'RELU', 'h1', 'h1_relu')
    dense('hidden_2', 'h1_relu', 'h2', 'w2', 'b2')
    b.add_activation('relu_2', 'RELU', 'h2', 'h2_relu')
    dense('category_logits', 'h2_relu', 'category_logits', 'wc', 'bc')
    b.add_softmax('category_probs', 'category_logits', 'category_probs')
    dense('mood_logits', 'h2_relu', 'mood_logits', 'wm', 'bm')
    b.add_activation('continuous_mood', 'SIGMOID', 'mood_logits', 'mood')
    b.add_concat_nd('director_concat', ['category_probs', 'mood'], 'director_out', axis=0)
    return b.spec


def main():
    weights = read_original_weights()
    spec = build_model(weights)
    ct.utils.save_spec(spec, str(CONVERTED))
    core = ov.Core()
    reference = core.compile_model(core.read_model(str(MODEL)), 'CPU', {'INFERENCE_PRECISION_HINT': 'f32'})
    output = reference.output(0)
    print('OpenVINO version:', ov.__version__, '; reference device: CPU')
    print('Core ML Tools version:', ct.__version__)
    print('Source XML SHA-256:', hashlib.sha256(MODEL.read_bytes()).hexdigest())
    print('Source BIN SHA-256:', hashlib.sha256(WEIGHTS.read_bytes()).hexdigest())
    vectors = [np.array([.45, .50, .42, .50, .35, .65, .50, 0, 1, 0, .48, .68, .20, .32, .15, .5], dtype=np.float32),
               np.zeros(16, dtype=np.float32), np.ones(16, dtype=np.float32)]
    rng = np.random.default_rng(266203)
    for _ in range(97):
        v = rng.random(16, dtype=np.float32)
        v[6] = rng.integers(0, 7) / 6
        v[7:10] = rng.integers(0, 2, size=3)
        vectors.append(v)
    refs = [np.asarray(reference({'features': v.reshape(1, 16)})[output]).reshape(-1) for v in vectors]
    for unit in (ct.ComputeUnit.CPU_ONLY, ct.ComputeUnit.CPU_AND_NE):
        print('Testing Core ML allowed compute units:', unit.name)
        model = ct.models.MLModel(str(CONVERTED), compute_units=unit)
        max_error = 0.0
        category_mismatches = 0
        elapsed = []
        for vec, expected in zip(vectors, refs):
            start = time.perf_counter()
            actual = np.asarray(model.predict({'features': vec})['director_out']).reshape(-1)
            elapsed.append((time.perf_counter() - start) * 1000)
            if actual.size != 10 or not np.isfinite(actual).all() or not np.isfinite(expected).all():
                raise RuntimeError('Model produced an invalid output')
            if np.any(actual < -0.01) or np.any(actual > 1.01) or not 0.95 <= actual[:5].sum() <= 1.05:
                raise RuntimeError('Model output violates director bounds')
            max_error = max(max_error, float(np.max(np.abs(actual - expected))))
            category_mismatches += int(np.argmax(actual[:5]) != np.argmax(expected[:5]))
        print(f'  {len(vectors)} vectors; max absolute error {max_error:.8g}; category mismatches {category_mismatches}; median wall time {np.median(elapsed):.3f} ms')
        if max_error > 0.002 or category_mismatches:
            raise RuntimeError('Core ML output differs from OpenVINO reference beyond probe tolerance')
    print('PASS: Core ML prediction matched OpenVINO CPU. CPU_AND_NE permits CPU fallback; Neural Engine execution is not verified.')


if __name__ == '__main__':
    try:
        main()
    except Exception as exc:
        print(f'Director probe FAILED: {exc}', file=sys.stderr)
        sys.exit(1)
