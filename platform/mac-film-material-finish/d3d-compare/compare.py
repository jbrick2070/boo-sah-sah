import math
import struct
import sys
from pathlib import Path

fmt = struct.Struct('<9f3I')
windows, mac = (Path(path).read_bytes() for path in sys.argv[1:3])
count = 5 * 4096
if len(windows) != count * fmt.size or len(mac) != len(windows):
    raise SystemExit('Invalid output sizes')
labels = ['tree trunk', 'tree foliage', 'lamp pole', 'grove trunk', 'unchanged']
for mode, label in enumerate(labels):
    max_color = (0.0, 0)
    max_hash = (0.0, 0)
    differing = over_1pct = glow_diff = 0
    sumsq = 0.0
    for seed in range(4096):
        offset = (mode * 4096 + seed) * fmt.size
        a, b = fmt.unpack_from(windows, offset), fmt.unpack_from(mac, offset)
        if not all(math.isfinite(x) for x in a[:9] + b[:9]):
            raise SystemExit(f'Nonfinite output: {label}, seed {seed}')
        d = max(abs(a[i] - b[i]) for i in range(8))
        dh = abs(a[8] - b[8]) if mode != 4 else 0.0
        differing += d > 1e-6
        over_1pct += d > .01
        glow_diff += a[9] != b[9]
        sumsq += sum((a[i] - b[i]) ** 2 for i in range(8))
        max_color = max(max_color, (d, seed))
        max_hash = max(max_hash, (dh, seed))
    print(f'{label}: {differing}/4096 material differences >1e-6, '
          f'{over_1pct} >0.01; max material {max_color[0]:.8f} at seed {max_color[1]}; '
          f'RMS {math.sqrt(sumsq/(4096*8)):.8f}; max hash {max_hash[0]:.8f} '
          f'at seed {max_hash[1]}; glow mismatches {glow_diff}')
