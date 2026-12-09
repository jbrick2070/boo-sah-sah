#!/usr/bin/env python3
"""Extract the source city selector and evaluator's Taipei kit rule."""
from pathlib import Path
import hashlib,sys
src=Path('src/render/trilogy_renderer.cpp').read_text()
evaluator=Path('platform/mac-scene-evaluator/ScenePackets.cpp').read_text()
def take(text,start,end):
    if text.count(start)!=1:raise SystemExit('Certificate source marker changed; review before regenerating')
    i=text.index(start);j=text.index(end,i);return text[i:j]
compose=take(src,'void composeAffine(', '\nusing BirdTransforms')
math=take(src,'void normalize(float v[3])','\nbool isCutoutMaterial')
chunks=take(src,'    void buildChunks() {','\n    void selectCity(')
select=take(src,'    void selectCity(', '\n    bool isPartActiveInShow(')
smoother=take(evaluator,'float smoother(float v)', '\nstd::optional<std::array<float,12>> world(')
kit=take(evaluator,'    if(kit==2 && part<=8) {','\n    if(kit==0 && part<76)')
result="// Shared evaluator SHA-256: "+hashlib.sha256(evaluator.encode()).hexdigest()+"\n"+'''// Generated from canonical Windows selector and shared scene evaluator.
// Run extract-certificate.py --write after reviewing source changes.
namespace macfilm::citycache::certsource {
using namespace boo;
struct DrawConstants {float rows[12]{};};
'''+compose+'\n'+math+'''
struct CityChunk {uint32_t kit=0;std::array<float,3> center{};float radius=0;std::vector<uint32_t> placements;};
struct SelectedPlacement {uint32_t id;std::array<float,3> detailScale;};
struct ModuleSelection {std::vector<SelectedPlacement> visible,rayOnly;};
struct CityBuilder {const CityModuleLayout& city;std::vector<CityChunk> chunks;
'''+chunks+'''
};
struct CitySelector {const CityModuleLayout& city;const std::vector<CityChunk>& chunks;std::vector<ModuleSelection> selectedModules;
'''+select+'''
};
'''+smoother+'''
std::array<float,12> taipeiKit(float sceneTime) {
    std::array<float,12> rows{};const uint32_t kit=2,part=0;
'''+kit+'''
    return rows;
}
}
'''
p=Path('platform/mac-film-city-cache/CertificateSource.inc')
if sys.argv[1:]==['--write']:p.write_text(result)
elif sys.argv[1:]==['--check']:
    if not p.exists() or p.read_text()!=result:raise SystemExit('City certificate source drift; review and regenerate')
else:raise SystemExit('Usage: extract-certificate.py --write|--check')
