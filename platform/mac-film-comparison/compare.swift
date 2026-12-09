import Foundation
import CoreGraphics
import ImageIO
import CryptoKit

struct Capture: Codable {
    let seconds:Int; let windows:String; let historicalMac:String; let freshSuffix:String; let provenance:String
}
struct Tile: Codable {
    let x:Int; let y:Int; let width:Int; let height:Int; let mae:Double; let errorSharePercent:Double
}
struct Result: Codable {
    let seconds:Int; let windowsPath:String; let windowsSHA256:String; let macSource:String; let macSHA256:String
    let provenance:String; let mae:Double; let rmse:Double; let p95ChannelError:Int; let pixelsOver32Percent:Double; let hotspots:[Tile]
}
struct CaptureMetadata: Codable {
    let device:String; let renderMode:String; let width:Int; let height:Int; let directorMode:String; let model:String; let audio:String; let codec:String; let particleMode:String
    let shaderLibrarySHA256:String; let bindingMapSHA256:String; let filmLibrarySHA256:String; let operatingSystem:String; let shaderDirectory:String; let shaderProvenance:String; let sourceRevision:String; let frames:[CaptureStatus]
}
struct CaptureStatus: Codable {
    let seconds:Int; let frame:UInt64; let timeline:UInt64; let file:String; let director:String; let audio:String; let opaque:String; let city:String; let glass:String; let extendedGlass:String; let caustics:String; let sharedCamera:String; let facades:String?; let cityMotion:String?; let cityPackets:Int; let glassPackets:Int; let extendedCopiedPixels:Int
}
struct Report: Codable {
    let mode:String; let repositoryRevision:String; let sourceState:String; let width:Int; let height:Int
    let interpretation:String; let workflowSHA256:[String:String]; let capture:CaptureMetadata?; let records:[Result]
}
struct CompareError: Error, CustomStringConvertible { let description:String; init(_ s:String){description=s} }
let width=640,height=360

func digest(_ url:URL) throws -> String {
    SHA256.hash(data:try Data(contentsOf:url)).map { String(format:"%02x",$0) }.joined()
}

func selfTest() throws {
    var a=[UInt8](repeating:0,count:width*height*4),b=a
    for i in stride(from:3,to:a.count,by:4) { a[i]=255; b[i]=255 }
    for y in 0..<120 { for x in 0..<160 { b[(y*width+x)*4]=64 } }
    let (mae,rmse,p95,over,tiles)=measure(a,b)
    guard abs(mae-64.0/36.0)<1e-9, abs(rmse-64.0/6.0)<1e-9, p95==0,
          abs(over-100.0/12.0)<1e-9, tiles[0].x==0, tiles[0].y==0,
          abs(tiles[0].mae-64.0/3.0)<1e-9, abs(tiles[0].errorSharePercent-100)<1e-9
    else { throw CompareError("Synthetic metric test failed") }
    let zero=measure(a,a)
    guard zero.0==0 && zero.1==0 && zero.2==0 && zero.3==0 else { throw CompareError("Identical image test failed") }
    print("Synthetic metric checks passed")
}

func load(_ url:URL) throws -> (pixels:[UInt8],hash:String) {
    let data=try Data(contentsOf:url)
    let hash=SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
    guard let source=CGImageSourceCreateWithData(data as CFData,nil),let image=CGImageSourceCreateImageAtIndex(source,0,nil),
          image.width==width && image.height==height else { throw CompareError("Expected a 640×360 image: \(url.path)") }
    var pixels=[UInt8](repeating:0,count:width*height*4)
    let ok=pixels.withUnsafeMutableBytes { raw -> Bool in
        guard let color=CGColorSpace(name:CGColorSpace.sRGB),
              let context=CGContext(data:raw.baseAddress,width:width,height:height,bitsPerComponent:8,bytesPerRow:width*4,
                                    space:color,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue) else { return false }
        // Bitmap memory row zero must correspond to the top of the source
        // image, so report coordinates and contact-sheet rows agree.
        context.draw(image,in:CGRect(x:0,y:0,width:width,height:height)); return true
    }
    guard ok else { throw CompareError("Could not decode: \(url.path)") }
    guard stride(from:3,to:pixels.count,by:4).allSatisfy({pixels[$0]==255}) else { throw CompareError("Non-opaque image: \(url.path)") }
    return (pixels,hash)
}

func measure(_ reference:[UInt8],_ actual:[UInt8]) -> (Double,Double,Int,Double,[Tile]) {
    var absolute=0.0,squared=0.0,over=0
    var histogram=[Int](repeating:0,count:256),tileSums=[Double](repeating:0,count:12)
    for y in 0..<height { for x in 0..<width {
        let p=(y*width+x)*4,tile=(y/120)*4+x/160
        var largest=0
        for c in 0..<3 {
            let d=abs(Int(reference[p+c])-Int(actual[p+c]))
            absolute+=Double(d); squared+=Double(d*d); histogram[d]+=1; tileSums[tile]+=Double(d)
            largest=max(largest,d)
        }
        if largest>32 { over+=1 }
    }}
    let n=Double(width*height*3),target=Int(ceil(n*0.95)); var total=0,p95=0
    for i in 0..<256 { total+=histogram[i]; if total>=target { p95=i; break } }
    let tiles=(0..<12).map { i in
        Tile(x:(i%4)*160,y:(i/4)*120,width:160,height:120,mae:tileSums[i]/Double(160*120*3),
             errorSharePercent:absolute>0 ? tileSums[i]*100/absolute : 0)
    }.sorted { $0.mae>$1.mae }
    return (absolute/n,sqrt(squared/n),p95,Double(over)*100/Double(width*height),Array(tiles.prefix(3)))
}

func writeContact(_ pairs:[([UInt8],[UInt8])],to url:URL) throws {
    let w=960,h=180*pairs.count
    var pixels=[UInt8](repeating:255,count:w*h*4)
    for (row,pair) in pairs.enumerated() { for y in 0..<180 { for x in 0..<320 {
        var left=[Int](repeating:0,count:3),right=left
        for dy in 0..<2 { for dx in 0..<2 {
            let s=((2*y+dy)*width+2*x+dx)*4
            for c in 0..<3 { left[c]+=Int(pair.0[s+c]);right[c]+=Int(pair.1[s+c]) }
        }}
        for c in 0..<3 {
            let a=left[c]/4,b=right[c]/4,base=((row*180+y)*w+x)*4+c
            pixels[base]=UInt8(a); pixels[base+320*4]=UInt8(b); pixels[base+640*4]=UInt8(min(255,abs(a-b)*3))
        }
    }}}
    let data=Data(pixels) as CFData
    guard let provider=CGDataProvider(data:data),let color=CGColorSpace(name:CGColorSpace.sRGB),
          let image=CGImage(width:w,height:h,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:w*4,space:color,
                            bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue),
                            provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent),
          let destination=CGImageDestinationCreateWithURL(url as CFURL,"public.png" as CFString,1,nil) else { throw CompareError("Could not construct contact sheet") }
    CGImageDestinationAddImage(destination,image,nil)
    guard CGImageDestinationFinalize(destination) else { throw CompareError("Could not save contact sheet") }
}

do {
    if CommandLine.arguments.count==2 && CommandLine.arguments[1]=="--self-test" { try selfTest(); exit(0) }
    guard CommandLine.arguments.count==7 else { throw CompareError("usage: compare <root> <fresh|historical|source> <capture-prefix> <output-dir> <revision> <source-state>") }
    let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true),mode=CommandLine.arguments[2]
    guard mode=="fresh" || mode=="historical" || mode=="source" else { throw CompareError("Expected fresh, historical or source mode") }
    let prefix=CommandLine.arguments[3],out=URL(fileURLWithPath:CommandLine.arguments[4],isDirectory:true)
    let captures=try JSONDecoder().decode([Capture].self,from:Data(contentsOf:root.appendingPathComponent("platform/mac-film-comparison/manifest.json")))
    let capture:CaptureMetadata? = mode == "source" ? try JSONDecoder().decode(CaptureMetadata.self,from:Data(contentsOf:out.appendingPathComponent("capture.json"))) : nil
    if let capture {
        guard capture.sourceRevision == CommandLine.arguments[5], capture.width == width, capture.height == height, capture.frames.map(\.seconds) == captures.map(\.seconds) else { throw CompareError("Capture metadata does not match revision, dimensions or manifest") }
    }
    var records=[Result](),pairs=[([UInt8],[UInt8])]()
    for c in captures {
        let windowsURL=root.appendingPathComponent(c.windows)
        let macURL=mode != "historical" ? URL(fileURLWithPath:prefix+c.freshSuffix) : root.appendingPathComponent(c.historicalMac)
        let reference=try load(windowsURL),actual=try load(macURL)
        let (mae,rmse,p95,over,hotspots)=measure(reference.pixels,actual.pixels)
        records.append(Result(seconds:c.seconds,windowsPath:c.windows,windowsSHA256:reference.hash,
                              macSource:mode != "historical" ? "generated 640×360 offscreen \(mode) graph at \(c.seconds)s" : c.historicalMac,
                              macSHA256:actual.hash,provenance:c.provenance,mae:mae,rmse:rmse,p95ChannelError:p95,pixelsOver32Percent:over,hotspots:hotspots))
        pairs.append((reference.pixels,actual.pixels))
    }
    let caveat="Windows 1440p raster references were downsampled to 640×360; Mac frames were rendered at 640×360. Capture binary provenance, antialiasing, lighting, director and effects are not fully matched. RGB errors are triage signals, not perceptual scores or proof of parity."
    let workflowNames=["manifest.json","compare.swift","run.sh","source-capture/main.swift","source-capture/build-and-capture.sh"]
    var workflowHashes=[String:String]()
    for name in workflowNames { workflowHashes[name]=try digest(root.appendingPathComponent("platform/mac-film-comparison/"+name)) }
    let report=Report(mode:mode,repositoryRevision:CommandLine.arguments[5],sourceState:CommandLine.arguments[6],width:width,height:height,interpretation:caveat,workflowSHA256:workflowHashes,capture:capture,records:records)
    let encoder=JSONEncoder(); encoder.outputFormatting=[.prettyPrinted,.sortedKeys]
    try encoder.encode(report).write(to:out.appendingPathComponent("metrics.json"),options:.atomic)
    try writeContact(pairs,to:out.appendingPathComponent("contact.png"))
    var text="# Film comparison: \(mode)\n\nRepository revision: `\(report.repositoryRevision)`. Source state: \(report.sourceState).\n\n\(caveat)\n\n"
    text += "Workflow input SHA-256 hashes are recorded in `metrics.json`.\n\n"
    if let capture {
        text += "Capture on \(capture.device), \(capture.operatingSystem): \(capture.renderMode). Director: \(capture.directorMode); \(capture.model); audio: \(capture.audio); codec: \(capture.codec). Source city is unavailable at 86s; the graph reports actual per-frame passes in `capture.json`.\n\n"
        text += "Prebuilt shader SHA-256: `\(capture.shaderLibrarySHA256)`; binding map SHA-256: `\(capture.bindingMapSHA256)`; compiled film library SHA-256: `\(capture.filmLibrarySHA256)`. \(capture.shaderProvenance). Comparing this result to older default captures also changes source revision and director inputs, so it does not isolate the effect of the source shaders.\n\n"
    }
    if mode=="historical" { text += "The Mac images come from different earlier builds; this is not a single current baseline.\n\n" }
    text += "Contact sheet rows follow ascending time; columns are Windows, Mac, and 3× amplified absolute RGB difference.\n\n![Windows, Mac and amplified difference](contact.png)\n\n"
    text += "| Time | RGB MAE | RGB RMSE | 95th percentile channel error | Pixels with any channel >32 | Largest 160×120 tiles by MAE (top-left x,y) |\n|---:|---:|---:|---:|---:|:---|\n"
    for r in records {
        let spots=r.hotspots.map { String(format:"(%d,%d) %.1f",$0.x,$0.y,$0.mae) }.joined(separator:", ")
        text += String(format:"| %d:%02d | %.2f | %.2f | %d | %.1f%% | %@ |\n",r.seconds/60,r.seconds%60,r.mae,r.rmse,r.p95ChannelError,r.pixelsOver32Percent,spots)
    }
    text += "\nBy whole-frame RGB MAE (higher indicates a larger measured pixel difference, not necessarily greater perceptual importance): "
    text += records.sorted { $0.mae>$1.mae }.map { String(format:"%d:%02d (%.2f)",$0.seconds/60,$0.seconds%60,$0.mae) }.joined(separator:", ") + ".\n\n"
    text += "Tile coordinates start at the top left. Each tile is 160×120 pixels; its score is mean absolute RGB difference in 8-bit sRGB code values. Full input paths, SHA-256 hashes, tile error shares and provenance notes are in `metrics.json`.\n"
    try text.write(to:out.appendingPathComponent("report.md"),atomically:true,encoding:.utf8)
    print("Compared \(records.count) frames; wrote report.md, metrics.json and contact.png")
} catch { fputs("FILM COMPARISON FAIL: \(error)\n",stderr); exit(1) }
