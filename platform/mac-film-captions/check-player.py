#!/usr/bin/env python3
"""Fail closed on the player-side caption and clean-texture wiring contract."""
from pathlib import Path
p=Path('platform/mac-film-player/main.swift').read_text()
required=('var captionsEnabled = true','view.addSubview(caption)',
          'FilmCaptionEvaluate(clockFrame,captionsEnabled ? 1 : 0,&result)',
          'syphon.publish(cleanTexture,on:command)',
          'action:#selector(toggleCaptions(_:)),keyEquivalent:"k"')
for item in required:
 if p.count(item)!=1:raise SystemExit('Missing or ambiguous player caption wiring: '+item)
start=p.index('            var cleanTexture: MTLTexture?')
end=p.index('syphon.publish(cleanTexture,on:command)',start)
if 'caption' in p[start:end].lower():raise SystemExit('Caption references entered the clean graph encoding path')
print('PASS player wiring: default-on, K toggle, presentation clock, AppKit subview and separate clean-texture publication')
