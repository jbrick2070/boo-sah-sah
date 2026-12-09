#!/usr/bin/env python3
"""Make a private instrumented graph; never edit through mirror symlinks."""
from pathlib import Path
import subprocess,sys
root=Path.cwd();work=Path(sys.argv[1]).resolve()
subprocess.run([sys.executable,str(root/'platform/mac-film-ray-profile/prepare.py'),str(work)],check=True)
checkout=work/'checkout'
def patch(relative,old,new):
 p=checkout/relative
 # The parent directory itself may be a mirror symlink; expand each such
 # ancestor before modifying any descendant so writes never hit the source.
 cursor=checkout
 for part in Path(relative).parts[:-1]:
  cursor=cursor/part
  if cursor.is_symlink():
   target=cursor.resolve();cursor.unlink();cursor.mkdir()
   for child in target.iterdir():(cursor/child.name).symlink_to(child,target_is_directory=child.is_dir())
 if p.is_symlink():
  data=p.read_text();p.unlink();p.write_text(data)
 s=p.read_text()
 if s.count(old)!=1:raise SystemExit(f'{relative}: expected one anchor; got {s.count(old)}: {old[:80]}')
 p.write_text(s.replace(old,new))
p='platform/mac-film-mesh/FilmMeshRenderer.mm'
patch(p,'#include <cmath>','#include <cmath>\n#include <cstdlib>')
patch(p,'if ((sceneOptions&4u) && !river) {','if ((sceneOptions&4u) && !(sceneOptions&262144u) && !river) {')
patch(p,'for (const auto& part : _taipeiSubmeshes) {','for (const auto& part : _taipeiSubmeshes) {\n            if (const char* selected=getenv("BOO_ATTRIBUTION_TAIPEI_PART")) if (part.part!=uint32_t(atoi(selected))) continue;')
patch(p,'if (_basinIndices && macfilm::taipeiPartActive(6,seconds)) {','if (_basinIndices && (!getenv("BOO_ATTRIBUTION_TAIPEI_PART") || atoi(getenv("BOO_ATTRIBUTION_TAIPEI_PART"))==6) && macfilm::taipeiPartActive(6,seconds)) {')
patch(p,'for (const auto& part : _microbialSubmeshes) {',
      'for (const auto& part : _microbialSubmeshes) {\n            if (const char* selected=getenv("BOO_ATTRIBUTION_MICROBIAL_PART")) if (part.part!=uint32_t(atoi(selected))) continue;')
p='platform/mac-film-integration/FilmPipeline.swift'
helper='''        let attributionDirectory = ProcessInfo.processInfo.environment["BOO_DEPTH_ATTRIBUTION_DIR"]
        let attributionFrame = attributionDirectory != nil && width == 640 && height == 360 && filmSample == 7_392_000
        func attributionSnapshot(_ texture:MTLTexture, _ name:String) throws {
            guard attributionFrame, let directory=attributionDirectory else { return }
            let row=width*4, pitch=(row + 255) & ~255
            guard let out=device.makeBuffer(length:pitch*height,options:.storageModeShared),
                  let blit=command.makeBlitCommandEncoder() else { throw PreviewError("Attribution readback unavailable") }
            blit.copy(from:texture,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(),sourceSize:MTLSize(width:width,height:height,depth:1),to:out,destinationOffset:0,destinationBytesPerRow:pitch,destinationBytesPerImage:pitch*height)
            blit.endEncoding()
            command.addCompletedHandler { done in
                guard done.status == .completed else { return }
                var data=Data(count:row*height)
                data.withUnsafeMutableBytes { dst in for y in 0..<height { memcpy(dst.baseAddress!.advanced(by:y*row),out.contents().advanced(by:y*pitch),row) } }
                try? data.write(to:URL(fileURLWithPath:directory).appendingPathComponent(name+".r32"),options:.atomic)
            }
        }
'''
patch(p,'        var finalDistance = targets.distance\n',helper+'        var finalDistance = targets.distance\n')
extra='''            try attributionSnapshot(targets.depth,"fallback-all")
            if attributionFrame {
                var flags: [(String,UInt32,Int?)] = [
                  ("orchid",1,nil), ("cathedral",2,nil), ("taipei",4|512|2048,nil),
                  ("parcel",4|262144|512,nil), ("city",4|262144|2048,nil),
                  ("microbial",128,nil), ("dawn",256,nil)]
                for part in 0..<9 { flags.append(("taipei-part-"+String(part),4|512|2048,part)) }
                for part in 220...227 { flags.append(("microbial-part-"+String(part),128,part)) }
                for (name,category,part) in flags {
                    unsetenv("BOO_ATTRIBUTION_TAIPEI_PART")
                    unsetenv("BOO_ATTRIBUTION_MICROBIAL_PART")
                    if let part {
                        let key = category == 128 ? "BOO_ATTRIBUTION_MICROBIAL_PART" : "BOO_ATTRIBUTION_TAIPEI_PART"
                        setenv(key,String(part),1)
                    }
                    let c=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:targets.hdr.pixelFormat,width:width,height:height,mipmapped:false)
                    c.storageMode = .private; c.usage = [.renderTarget,.shaderRead]
                    let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.depth32Float,width:width,height:height,mipmapped:false)
                    d.storageMode = .private; d.usage = [.renderTarget,.shaderRead]
                    let z=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r32Float,width:width,height:height,mipmapped:false)
                    z.storageMode = .private; z.usage = [.renderTarget,.shaderRead]
                    guard let color=device.makeTexture(descriptor:c), let depth=device.makeTexture(descriptor:d),
                          let distance=device.makeTexture(descriptor:z) else { throw PreviewError("Attribution texture allocation failed") }
                    let pass=renderPass(to:color,load:.clear)
                    pass.colorAttachments[1].texture=distance;pass.colorAttachments[1].loadAction = .clear;pass.colorAttachments[1].storeAction = .store
                    pass.depthAttachment.texture=depth;pass.depthAttachment.loadAction = .clear;pass.depthAttachment.storeAction = .store;pass.depthAttachment.clearDepth=1
                    guard let enc=command.makeRenderCommandEncoder(descriptor:pass) else {throw PreviewError("Attribution encoder unavailable")}
                    let sharedOptions:UInt32 = (useDawnWindow ? 1024 : 0) | (useOrchidGlass ? 4096 : 0) | (useExtended ? 32768 : 0) | (replaceTaipeiPool ? 131072 : 0)
                    mesh.encode(enc,seconds:seconds,aspect:Float(width)/Float(height),materialOptions:7,sceneOptions:category|sharedOptions,sceneDistance:targets.distance)
                    enc.endEncoding()
                    try attributionSnapshot(depth,name)
                }
                unsetenv("BOO_ATTRIBUTION_TAIPEI_PART")
                unsetenv("BOO_ATTRIBUTION_MICROBIAL_PART")
            }
'''
patch(p,'            base.endEncoding()\n','            base.endEncoding()\n'+extra)
patch(p,'#if BOO_ORIGINAL_RAY_OVERLAY\n            if sourceOpaqueEncoded, let ray = originalRayPass, originalCityMotionSolidPackets > 0', '            try attributionSnapshot(targets.depth,"graph-before-ray")\n#if BOO_ORIGINAL_RAY_OVERLAY\n            if sourceOpaqueEncoded, let ray = originalRayPass, originalCityMotionSolidPackets > 0')
p='platform/mac-film-quality-sweep/main.swift'
patch(p,'let shots=[154,250],warm=8,n=8','let shots=[154],warm=8,n=1')
patch(p,'[(640,360,false),(2560,1440,false)]','[(640,360,false)]')
print('Private attribution graph prepared at',checkout)
