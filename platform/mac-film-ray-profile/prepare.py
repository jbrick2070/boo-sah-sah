"""Create an isolated instrumented graph without replacing the user's renderer or shader binary."""
from pathlib import Path
import sys
root=Path.cwd().resolve();work=Path(sys.argv[1]).resolve();out=work/'checkout';out.mkdir()
here=root/'platform/mac-film-ray-profile'
patches={}
def get(rel):return patches.get(rel) or (root/rel).read_text()
def replace(rel,old,new,n=1):
 s=get(rel);assert s.count(old)==n,(rel,old,s.count(old));patches[rel]=s.replace(old,new)
m='platform/mac-film-integration/FilmPipeline.swift'
for source,alias,expr,tag in [(m,'command','scenePass','background.clear'),(m,'command','glassPass','legacy.glass'),(m,'command','pass',None),('platform/mac-film-history/History.swift','c','d','spatial.filter'),('platform/mac-film-ray-resolve/SourceRayResolve.swift','cmd','p','spatial.composite')]:
 import re
 s=get(source);p=re.compile(re.escape(alias)+r'\.makeRenderCommandEncoder\(descriptor:\s*'+expr+r'\)');s,n=p.subn('BooProfRender('+alias+','+expr+','+('"'+tag+'"' if tag else '(pipeline.label ?? "render")')+')',s);assert n==1;patches[source]=s
replace(m,'let base = command.makeRenderCommandEncoder(descriptor:meshPass)','let base = BooProfRender(command,meshPass,"fallback.mesh")')
replace(m,'let encoder = command.makeRenderCommandEncoder(descriptor:meshPass)','let encoder = BooProfRender(command,meshPass,"original.raster")')
replace(m,'command.makeComputeCommandEncoder()','BooProfCompute(command,"tensor")')
replace(m,'command.makeBlitCommandEncoder()','BooProfBlit(command,"graph.blit")',5)
m='platform/mac-film-ray-atlas/RayAtlas.mm'
replace(m,'auto enc = [cb accelerationStructureCommandEncoder];\n        require(cb && enc, "TLAS', 'auto enc = current ? BooProfAS(current,@"current.TLAS") : [cb accelerationStructureCommandEncoder];\n        require(cb && enc, "TLAS')
replace(m,'if (current) {\n            for(auto g:used)', '''if(current && getenv("BOO_PROFILE_PACKET")) {std::vector<uint32_t> cnt;for(auto &r:ranges)cnt.push_back(r.count);std::filesystem::path path=getenv("BOO_PROFILE_PACKET");[[NSData dataWithBytes:cnt.data() length:cnt.size()*4] writeToFile:@((path/"counts.bin").c_str()) atomically:YES];}
        if (current) {
            for(auto g:used)''')
m='platform/mac-film-ray-overlay/RayOverlay.mm'
replace(m,'namespace macfilm::rays {','#include "../mac-film-ray-profile/Capture.inc"\nnamespace macfilm::rays {')
replace(m,'auto en = [cb renderCommandEncoderWithDescriptor:pass];',(here/'capture-body.inc').read_text()+'\n        auto en = BooProfRender(cb,pass,@"original.ray");')
replace(m,'        return {true, s.authoredOpaque.size()', (here/'capture-after.inc').read_text()+'\n        return {true, s.authoredOpaque.size()')
for source in [m,'platform/mac-film-ray-atlas/RayAtlas.mm','platform/mac-film-integration/Bridging.h']:
 patches[source]='#import "../mac-film-ray-profile/Profile.h"\n'+get(source)
m='platform/mac-film-integration/verify.sh'
replace(m,'source platform/mac-film-ray-overlay/optional-build.sh','source platform/mac-film-ray-overlay/optional-build.sh\nxcrun clang++ -std=c++20 -O2 -fobjc-arc -c platform/mac-film-ray-profile/Profile.mm -o "$build/Profile.o"\nray_objects+=("$build/Profile.o")')
m='platform/mac-film-quality-sweep/main.swift'
replace(m,'let shots=[32,86,105,148,154,175,196,250,298,350],warm=8,n=24','let shots=[154,250],warm=8,n=8')
replace(m,'try g.encode(cb,to:pass', '''let profile=Bool(w==2560 && phase=="measure")
            if profile {BooProfBegin(cb,dest.appendingPathComponent("stage-\\(sec)-\\(i).json").path)}
            try g.encode(cb,to:pass''')
replace(m,'let t2=ticks()','let t2=ticks();if profile {BooProfEnd(cb)}')
replace(m,'[(2560,1440,false),(1920,1080,true),(1920,1080,false),(2560,1440,true)]','[(640,360,false),(2560,1440,false)]')
# Include the graph's native particle and refraction passes as well as Swift encoders.
for src,name in [('platform/mac-film-particles/FilmParticleRenderer.mm','particles'),('platform/mac-film-rotor-wash/RotorWashRenderer.mm','rotor')]:
 patches[src]='#import "../mac-film-ray-profile/Profile.h"\n'+get(src)
 replace(src,'[command computeCommandEncoder]','BooProfCompute(command,@"'+name+'.compute")')
 replace(src,'[command renderCommandEncoderWithDescriptor:pass]','BooProfRender(command,pass,@"'+name+'.draw")')
src='platform/mac-film-original-graph/OriginalOpaqueRenderer.mm';patches[src]='#import "../mac-film-ray-profile/Profile.h"\n'+get(src)
src='platform/mac-film-original-glass/OriginalGlassPass.inc'
replace(src,'[command blitCommandEncoder]','BooProfBlit(command,@"glass.snapshot")')
replace(src,'[command renderCommandEncoderWithDescriptor:pass]','BooProfRender(command,pass,@"glass.draw")')
if len(sys.argv)>2 and sys.argv[2] in ('paired','identity'):
 m='platform/mac-film-ray-overlay/RayOverlay.mm'
 replace(m,'id<MTLRenderPipelineState> pso,splitPSO;', 'id<MTLRenderPipelineState> pso,splitPSO,fast;')
 replace(m,'    return bool(p_->splitPSO);','''    if(const char *f=getenv("BOO_SPECIALIZED_LIB")){
        auto l=[p_->device newLibraryWithURL:[NSURL fileURLWithPath:@(f)] error:&error];
        MTLRenderPipelineDescriptor *fast=[pd copy];fast.fragmentFunction=[l newFunctionWithName:@"PSMain"];
        if(fast.fragmentFunction)p_->fast=[p_->device newRenderPipelineStateWithDescriptor:fast error:&error];
        if(!p_->fast) {why="No tested specialized PSO";return false;}
    }
    return bool(p_->splitPSO);''')
 replace(m,'[en setRenderPipelineState:split ? p_->splitPSO : p_->pso];','''const bool fastRequested=getenv("BOO_USE_SPECIALIZED") && std::string_view(getenv("BOO_USE_SPECIALIZED"))=="1";
        const bool fast=fastRequested && p_->fast && split && scene.interFlags==0x01099010u && scene.canonical==1 && scene.accumFrame==0;
        BooProfRecipe(fast,scene.interFlags);
        [en setRenderPipelineState:fast ? p_->fast : split ? p_->splitPSO : p_->pso];''')
 replace(m,'if(exporting){std::filesystem::path dir(exportDir);','if(exporting || getenv("BOO_COMPARE_GUIDES")){std::filesystem::path dir(exporting?exportDir:getenv("BOO_COMPARE_GUIDES"));')
 m='platform/mac-film-quality-sweep/main.swift'
 start=get(m);start=start[:start.index('func run(_ w:Int')];start=start.replace('let shots=[154,250],warm=8,n=8','let warm=8')
 patches[m]=start+(here/'Pair.swift.inc').read_text()
if len(sys.argv)>2 and sys.argv[2]=='identity':
 m='platform/mac-film-quality-sweep/main.swift'
 replace(m,'let seq=UInt64(sec);dir.beginSeek(seq)', 'let seq=UInt64(sec),gate=FilmSharedCamera();dir.beginSeek(seq);gate.beginSeek(seq)')
 replace(m,'let cb=graph.queue.makeCommandBuffer()!,profile=measured && w==2560','let cb=graph.queue.makeCommandBuffer()!,profile=false')
 replace(m,'for i in 0..<8{let l=live(i);_=try draw(l,false,i);', '''for i in 0..<8{var l=live(i),s=FilmSharedCameraSnapshot();try gate.resolve(&l,frame:l.frame,timeline:seq,width:UInt32(w),height:UInt32(h),out:&s);_=try draw(l,false,i);''')
 replace(m,'let l=live(i);guard l.valid', '''var l=live(i),s=FilmSharedCameraSnapshot();try gate.resolve(&l,frame:l.frame,timeline:seq,width:UInt32(w),height:UInt32(h),out:&s)
     let stop=Date().addingTimeInterval(20);while !graph.prefetchOriginalRay(sample:Int64(l.frame),timeline:seq,live:l,camera:s){guard Date()<stop else{throw PreviewError("Shared exact TLAS unavailable")};Thread.sleep(forTimeInterval:0.002)}
     let _=try draw(l,false,i);let aa=read()
     guard !graph.originalRayStatus.contains("exact current TLAS") else{throw PreviewError("Rebuilt reference TLAS instead of using a shared exact publication")}
     guard l.valid''')
 replace(m,'let v=first ? a:b,base=first ? b:a', '''let v=first ? a:b,base=first ? b:a
     guard !graph.originalRayStatus.contains("exact current TLAS") else{throw PreviewError("Rebuilt comparison TLAS")}
     let originalImage=first ? imgB:imgA,repeatExact=(originalImage==aa)''')
 replace(m,'["w":w,"h":h,"sec":sec,','["originalRepeatExact":repeatExact,"w":w,"h":h,"sec":sec,')
 replace(m,'let a=try draw(l,first,i,true),imgA=read(),b=try draw(l,!first,i,true),imgB=read()', '''let a=try draw(l,first,i,true),imgA=read()
     if i==8 { _=try capture(t,"input-\\(h)-\\(sec)-"+(first ? "variant":"original"),false) }
     let b=try draw(l,!first,i,true),imgB=read()
     if i==8 { _=try capture(t,"input-\\(h)-\\(sec)-"+(!first ? "variant":"original"),false) }''')
 # The low-path mismatch must decline specialization while still executing original rays.
 replace(m,'   print("Completed paired', '''   guard graph.setOriginalPathLevel(1) else{throw PreviewError("Low-mode fixture failed")}
   let alternate=live(n+8);var low=try draw(alternate,true,n+8);let stop=Date().addingTimeInterval(12)
   while !graph.originalRayEncoded && Date()<stop {low=try draw(alternate,true,n+8)}
   guard graph.originalRayEncoded && !low.2 && low.1 == -1 else{throw PreviewError("Unsupported recipe failed to keep original shader")}
   guard graph.setOriginalPathLevel(3) else{throw PreviewError("High restore failed")}
   print("PASS unmatched recipe used original source shader")
   print("Completed paired''')
# Real directories along patched paths, symlinks for every unmodified subtree. Never write through a link.
def make(source,dest):
 for p in source.iterdir():
  if p.name=='.git':continue
  rel=str(p.relative_to(root));q=dest/p.name
  if rel in patches:q.write_text(patches[rel])
  elif any(s.startswith(rel+'/') for s in patches):q.mkdir();make(p,q)
  else:q.symlink_to(p,target_is_directory=p.is_dir())
make(root,out)
