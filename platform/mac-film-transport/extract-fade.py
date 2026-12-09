#!/usr/bin/env python3
"""Pin the exact original end-fade decision to src/app/main.cpp."""
import argparse,pathlib,textwrap
here=pathlib.Path(__file__).resolve().parent;root=here.parent.parent
p=argparse.ArgumentParser(description=__doc__);p.add_argument('--check',action='store_true');args=p.parse_args()
source=(root/'src/app/main.cpp').read_text()
start='            constexpr double kEndFadeSeconds = 8.0;\n';end='            audio.setEndFade(endFade);'
if source.count(start)!=1 or source.count(end)!=1:raise SystemExit('Original end-fade markers changed; review before regenerating')
body=source[source.index(start):source.index(end)];output='// Generated from src/app/main.cpp by extract-fade.py; do not edit.\n'+textwrap.dedent(body)
path=here/'OriginalEndFade.inc'
if args.check:
 if not path.exists() or path.read_text()!=output:raise SystemExit('Original end-fade source drift; review and regenerate')
 print('PASS original end-fade source matches generated policy')
else:path.write_text(output)
