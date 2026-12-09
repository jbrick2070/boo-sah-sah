import Foundation
import CoreGraphics
import ImageIO
import CoreText
let args=CommandLine.arguments,raw=URL(fileURLWithPath:args[1]),out=URL(fileURLWithPath:args[2]),root=URL(fileURLWithPath:args[3])
let refs=(try! JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("platform/mac-film-comparison/manifest.json")))) as! [[String:Any]]
let shots=[32,86,105,148,154,175,196,250,298,350]
let tile=352,th=198,label=20,W=tile*3,H=(th+label)*shots.count,col=CGColorSpace(name:CGColorSpace.sRGB)!
for h in [1440,1080] {
 let c=CGContext(data:nil,width:W,height:H,bitsPerComponent:8,bytesPerRow:W*4,space:col,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!
 c.setFillColor(gray:0.075,alpha:1);c.fill(CGRect(x:0,y:0,width:W,height:H))
 for (i,s) in shots.enumerated(){
  let y=H-(i+1)*(th+label)
  let ref=refs.first{($0["seconds"] as? Int)==s}?["windows"] as? String
  let urls:[URL?]=[ref.map{root.appendingPathComponent($0)},raw.appendingPathComponent("\(h)-practical-\(s).jpg"),raw.appendingPathComponent("\(h)-path-\(s).jpg")]
  for (j,url) in urls.enumerated(){
   if let url,let file=CGImageSourceCreateWithURL(url as CFURL,nil),let image=CGImageSourceCreateImageAtIndex(file,0,nil){
    c.interpolationQuality = .high;c.draw(image,in:CGRect(x:j*tile,y:y,width:tile,height:th))
   }
   let title="\(s)s   "+(["Retained Windows raster", "M6 practical lights requested", "M6 high path requested"][j])+(url==nil ? " (no frame)":"")
   let attrs:[NSAttributedString.Key:Any]=[NSAttributedString.Key(kCTFontAttributeName as String):CTFontCreateWithName("Helvetica" as CFString,11,nil),NSAttributedString.Key(kCTForegroundColorAttributeName as String):CGColor(gray:0.96,alpha:1)]
   c.textPosition=CGPoint(x:j*tile+5,y:y+th+5);CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string:title,attributes:attrs)),c)
  }
 }
 let url=out.appendingPathComponent("contact-\(h).jpg")
 let sink=CGImageDestinationCreateWithURL(url as CFURL,"public.jpeg" as CFString,1,nil)!
 CGImageDestinationAddImage(sink,c.makeImage()!,[kCGImageDestinationLossyCompressionQuality:0.88] as CFDictionary)
 precondition(CGImageDestinationFinalize(sink))
}
