#!/usr/bin/env python3
"""Generate a film-only Metal variant of the checked-in Taipei preview shader.

The translated shader contains seven inlined copies of the prototype flower's
SDF, including surface-normal and refraction queries. Remove the flower from
all of them, including its bounding-distance shortcut; preserve the remaining
prototype scene. The original shader and the verified preview are untouched.
The pinned input and strict pattern checks prevent silently editing a different
shader when the translation changes.
"""
import hashlib
import re
import sys
from pathlib import Path

src = Path('platform/mac-taipei/generated/scene.metal').read_bytes()
if hashlib.sha256(src).hexdigest() != '9f77c9c73f6073b1202cec50cadef886998f3c149db4c2118b6f6eadd8237f9e':
    raise SystemExit('Taipei scene shader changed; review the film-only transformation')
s = src.decode('utf-8')
pattern = re.compile(r'if \((_[0-9]+) < 2\.75\)\s*\{')
matches = list(pattern.finditer(s))
if len(matches) != 7:
    raise SystemExit(f'Expected seven inlined flower queries, found {len(matches)}')

def block_end(start):
    depth = 1
    while depth:
        if start >= len(s): raise ValueError('unterminated shader block')
        depth += (s[start] == '{') - (s[start] == '}')
        start += 1
    return start

edits = []
for m in matches:
    distance = m.group(1)
    end = block_end(m.end())
    other = re.match(r'\s*else\s*\{', s[end:])
    if not other: raise SystemExit('flower query lacks expected else block')
    start = end + other.end()
    other_end = block_end(start)
    body = s[start:other_end-1]
    bounded = re.compile(r'precise::min\((_[0-9]+), ' + re.escape(distance) + r' - 2\.4500000476837158203125\)')
    body, count = bounded.subn(r'\1', body)
    if count != 1: raise SystemExit('flower distance bound did not match')
    edits.append((m.start(), other_end, '{' + body + '}'))
for begin, end, replacement in reversed(edits):
    s = s[:begin] + replacement + s[end:]
Path(sys.argv[1]).write_text(s)
