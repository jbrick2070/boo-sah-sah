#!/usr/bin/env python3
"""Inject test-only inputs into a committed source-renderer copy, never the player."""
import pathlib,sys
source=pathlib.Path(sys.argv[1]).read_text()
header='''\n#include "../mac-film-live-scene/LiveScene.hpp"
#include <cstring>
static boo::mac::LiveScene::Output fixtureInput{};
static bool fixtureValid=false;
extern "C" bool BSSFixtureSet(const boo::mac::LiveScene::Output* input) {
    fixtureValid=false;
    if(!input || !input->valid)return false;
    fixtureInput=*input;fixtureValid=true;return true;
}
'''
marker='struct Draw {'
if source.count(marker)!=1: raise SystemExit('Original renderer Draw marker changed')
source=source.replace(marker,header+'\n'+marker,1)
start=source.index('- (BOOL)encodeImpl:')
needle='''        boo::FrameContext frame{}; frame.samplePosition=int64_t(double(seconds)*48000); frame.motionScale=1;
        auto camera=macfilm::filmCamera(frame.samplePosition); boo::scene::Evaluation eval; std::string why;'''
replacement='''        need(fixtureValid,"Live fixture input unavailable");
        auto frame=fixtureInput.controls.frame;auto camera=fixtureInput.camera;
        need(std::abs(double(frame.samplePosition)/frame.sampleRate-seconds)<0.0001,"Live fixture time mismatch");
        need(fixtureInput.scene.constants.width==width && fixtureInput.scene.constants.height==height,"Live fixture viewport mismatch");
        need(std::memcmp(fixtureInput.scene.constants.eye,camera.eye,sizeof(camera.eye))==0 &&
             fixtureInput.scene.constants.fov==camera.fovYRadians && fixtureInput.scene.constants.reveal==camera.revealOpen01,
             "Live fixture camera mismatch");
        boo::scene::Evaluation eval; std::string why;'''
if source[start:].count(needle)!=1: raise SystemExit('Original renderer frame marker changed')
source=source[:start]+source[start:].replace(needle,replacement,1)
start=source.index('- (BOOL)encodeImpl:')
a=source.index('        Scene scene{}; scene.fov=camera.fovYRadians;',start)
b=source.index('        NSString* fs=glass?',a)
source=source[:a]+'''        static_assert(sizeof(Scene)==sizeof(boo::mac::FilmSceneConstants));
        need(eval.activeKit==fixtureInput.scene.constants.act,"Live fixture scene route mismatch");
        Scene scene{};std::memcpy(&scene,&fixtureInput.scene.constants,sizeof(scene));
'''+source[b:]
pathlib.Path(sys.argv[2]).write_text(source)
