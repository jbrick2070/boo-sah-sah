#!/usr/bin/env python3
"""Compile the unchanged Windows activation method as a separate test oracle."""
from pathlib import Path
import sys
src=Path('src/render/trilogy_renderer.cpp').read_text()
start='    bool isPartActiveInShow('
end='\n    // The buildings of one city'
if src.count(start)!=1 or end not in src[src.index(start):]: raise SystemExit('Windows activation source changed')
i=src.index(start); method=src[i:src.index(end,i)]
Path(sys.argv[1]).write_text('''#include "boo/api.hpp"
#include "boo/bmesh.hpp"
#include "boo/city_modules.hpp"
#include "boo/last_light.hpp"
#include "boo/wind_banner.hpp"
namespace boo {
struct SourcePartForTest { BmeshSubmesh sub; uint32_t kit; };
struct SourceSelectorForTest {
    using Part = SourcePartForTest;
    ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;
'''+method+'''
};
bool sourceSelectionReference(uint32_t kit,uint32_t part,float time) {
    SourcePartForTest p{}; p.kit=kit; p.sub.part=part;
    return SourceSelectorForTest{}.isPartActiveInShow(p,time);
}
}
''')
