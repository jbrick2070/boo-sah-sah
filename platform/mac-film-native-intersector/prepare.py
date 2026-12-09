"""Build an independent mirror with an optional linked alpha-test function for diagnostic A/B draws."""
from pathlib import Path
import sys,subprocess
work=Path(sys.argv[1]).resolve();mode=sys.argv[2];assert mode in ('identity','paired');work.mkdir(exist_ok=False,parents=True)
subprocess.run([sys.executable,'platform/mac-film-ray-profile/prepare.py',work,mode],check=True)
out=work/'checkout';here=Path(__file__).resolve().parent
def edit(name,fn):
 p=out/name
 if p.parent.is_symlink():
  real=p.parent.resolve();p.parent.unlink();p.parent.mkdir()
  for a in real.iterdir():(p.parent/a.name).symlink_to(a,target_is_directory=a.is_dir())
 data=p.read_text()
 if p.is_symlink():p.unlink()
 p.write_text(fn(data))
def sub(s,a,b):assert s.count(a)==1,(a,s.count(a));return s.replace(a,b)
def overlay(s):
 s=sub(s,'id<MTLRenderPipelineState> pso,splitPSO,fast;','id<MTLRenderPipelineState> pso,splitPSO,fast; id<MTLFunction> alpha; id<MTLArgumentEncoder> alphaArgs; id<MTLFunctionHandle> alphaHandle;')
 s=sub(s,'if(fast.fragmentFunction)p_->fast=', '''p_->alpha=[l newFunctionWithName:@"nativeAlpha"]; if(!p_->alpha){why="No alpha function";return false;}
        p_->alphaArgs=[p_->alpha newArgumentEncoderWithBufferIndex:0];
        MTLLinkedFunctions *link=[MTLLinkedFunctions new];link.functions=@[p_->alpha];fast.fragmentLinkedFunctions=link;
        fast.maxFragmentCallStackDepth=2;
        if(fast.fragmentFunction)p_->fast=''')
 s=sub(s,'if(!p_->fast) {why="No tested specialized PSO";return false;}', '''if(!p_->fast){ why=error.localizedDescription.UTF8String ?: "No native intersector PSO";return false; }
        p_->alphaHandle=[p_->fast functionHandleWithFunction:p_->alpha stage:MTLRenderStageFragment];
        if(!p_->alphaArgs || !p_->alphaHandle){why="Missing linked alpha function handle or resources";return false;}''')
 s=sub(s,'[en setFragmentAccelerationStructure:s.scene atBufferIndex:6];','''if(fast) {
            auto tdesc=[MTLIntersectionFunctionTableDescriptor new];tdesc.functionCount=1;
            auto table=[p_->fast newIntersectionFunctionTableWithDescriptor:tdesc stage:MTLRenderStageFragment];
            auto ab=[p_->device newBufferWithLength:p_->alphaArgs.encodedLength options:MTLResourceStorageModeShared];
            ok(table && ab,"Missing native alpha table");[p_->alphaArgs setArgumentBuffer:ab offset:0];
            for(unsigned i=0;i<4;++i)[p_->alphaArgs setBuffer:buffers[i] offset:0 atIndex:i];
            [p_->alphaArgs setTexture:textures[1] atIndex:4];[p_->alphaArgs setSamplerState:samplers[1] atIndex:5];
            [table setFunction:p_->alphaHandle atIndex:0];[table setBuffer:ab offset:0 atIndex:0];
            [en useResource:ab usage:MTLResourceUsageRead stages:MTLRenderStageFragment];
            [en setFragmentIntersectionFunctionTable:table atBufferIndex:10];
        }
        [en setFragmentAccelerationStructure:s.scene atBufferIndex:6];''')
 return s
edit('platform/mac-film-ray-overlay/RayOverlay.mm',overlay)
edit('platform/mac-film-original-graph/OriginalOpaqueRenderer.mm',lambda s:sub(s,'sd.maxAnisotropy=[key','sd.supportArgumentBuffers=[key isEqual:@"anisoWrap"]; sd.maxAnisotropy=[key'))
def driver(s):
 s=sub(s,'let marker=receipt?.fourPathMarker(for:cb) ?? -1','let marker=receipt?.fourPathMarker(for:cb) ?? -1; lastQuery=receipt?.queryCount(forCommand:cb) ?? 0')
 s=sub(s,'func draw(_ l:','var lastQuery:UInt=0\n   func draw(_ l:')
 s=sub(s,'let a=try draw(l,first,i,true),imgA=read()','let a=try draw(l,first,i,true),aq=lastQuery,imgA=read()')
 s=sub(s,'var row:[String:Any]=[','var row:[String:Any]=["originalQueries":first ? lastQuery:aq,"nativeQueries":first ? aq:lastQuery,')
 if mode=='identity':
  s=sub(s,'let aa=read()', 'let aa=read(),originalReferenceQueries=lastQuery')
  s=sub(s,'["originalQueries":', '["originalReferenceQueries":originalReferenceQueries,"originalQueries":')
 return s
edit('platform/mac-film-quality-sweep/main.swift',driver)
