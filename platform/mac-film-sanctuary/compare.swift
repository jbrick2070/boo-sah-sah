import Foundation
import CoreGraphics
import ImageIO
func load(_ path:String) -> [UInt8] {
    let url=URL(fileURLWithPath:path) as CFURL
    guard let source=CGImageSourceCreateWithURL(url,nil),let image=CGImageSourceCreateImageAtIndex(source,0,nil),image.width==640,image.height==360 else { fatalError("Unexpected image size") }
    var data=[UInt8](repeating:0,count:640*360*4)
    data.withUnsafeMutableBytes { raw in
        let color=CGColorSpace(name:CGColorSpace.sRGB)!
        let ctx=CGContext(data:raw.baseAddress!,width:640,height:360,bitsPerComponent:8,bytesPerRow:640*4,space:color,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue|CGBitmapInfo.byteOrder32Big.rawValue)!
        ctx.translateBy(x:0,y:360);ctx.scaleBy(x:1,y:-1)
        ctx.draw(image,in:CGRect(x:0,y:0,width:640,height:360))
    }
    return data
}
let reference=load(CommandLine.arguments[1]),before=load(CommandLine.arguments[2]),after=load(CommandLine.arguments[3])
func metric(_ sample:[UInt8],_ x0:Int,_ x1:Int,_ y0:Int,_ y1:Int)->(Double,Double) {
    var absolute=0.0,squared=0.0,n=0.0
    for y in y0..<y1 { for x in x0..<x1 { let base=(y*640+x)*4;for c in 0..<3 { let d=Double(Int(sample[base+c])-Int(reference[base+c]));absolute += abs(d);squared += d*d;n += 1 } } }
    return (absolute/n,sqrt(squared/n))
}
for (label,x0,x1,y0,y1) in [("entire",0,640,0,360),("top-left visual sky region",0,240,305,360),("bottom-left visual region",0,240,0,55)] {
    let a=metric(before,x0,x1,y0,y1), b=metric(after,x0,x1,y0,y1)
    print(String(format:"%@: before RGB MAE %.3f RMSE %.3f; after MAE %.3f RMSE %.3f (8-bit sRGB codes)",label,a.0,a.1,b.0,b.1))
}
