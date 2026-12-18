import Foundation
import CoreGraphics
import CoreImage
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ARImages {
    static func load(_ url: URL, maximum: Int = 1200) -> CGImage? {
        guard let source=CGImageSourceCreateWithURL(url as CFURL,nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source,0,[kCGImageSourceCreateThumbnailFromImageAlways:true,
            kCGImageSourceCreateThumbnailWithTransform:true,kCGImageSourceThumbnailMaxPixelSize:maximum] as CFDictionary)
    }
    static func decode(_ data: Data) -> CGImage? {
        guard let s=CGImageSourceCreateWithData(data as CFData,nil),
              let props=CGImageSourceCopyPropertiesAtIndex(s,0,nil) as? [CFString:Any],
              let w=props[kCGImagePropertyPixelWidth] as? Int, let h=props[kCGImagePropertyPixelHeight] as? Int,
              w>0,h>0,w<=1600,h<=1600 else { return nil }
        return CGImageSourceCreateImageAtIndex(s,0,nil)
    }
    static func resize(_ image: CGImage, maximum: Int) -> CGImage? {
        let scale=min(1,Double(maximum)/Double(max(image.width,image.height)))
        let w=max(1,Int(Double(image.width)*scale)),h=max(1,Int(Double(image.height)*scale))
        guard let c=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.draw(image,in:CGRect(x:0,y:0,width:w,height:h));return c.makeImage()
    }
    static func jpeg(_ image: CGImage) -> Data? {
        for quality in [0.62,0.48,0.34,0.22] {
        let data=NSMutableData()
        guard let d=CGImageDestinationCreateWithData(data,UTType.jpeg.identifier as CFString,1,nil) else {return nil}
        CGImageDestinationAddImage(d,image,[kCGImageDestinationLossyCompressionQuality:quality] as CFDictionary)
        if CGImageDestinationFinalize(d),data.length<190_000 {return data as Data}
        }
        return nil
    }
}

nonisolated struct ARGrayImage: Sendable {
    var width: Int
    var height: Int
    var pixels: [UInt8] // top-left
    init?(image: CGImage) {
        let scale=min(1,640.0/Double(max(image.width,image.height)))
        width=max(1,Int(Double(image.width)*scale));height=max(1,Int(Double(image.height)*scale))
        let w=width,h=height
        var data=[UInt8](repeating:0,count:w*h)
        let ok=data.withUnsafeMutableBytes { raw -> Bool in
            guard let c=CGContext(data:raw.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,
                space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0) else {return false}
            c.interpolationQuality = .high
            c.draw(image,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        guard ok else {return nil};pixels=data
    }
    init(width: Int,height: Int,pixels: [UInt8]) {self.width=width;self.height=height;self.pixels=pixels}
    func patch(x: Int,y: Int,radius: Int = 8) -> [Double]? {
        guard x>=radius,y>=radius,x+radius<width,y+radius<height else{return nil}
        var values=[Double]();values.reserveCapacity(81)
        for dy in stride(from:-radius,through:radius,by:2) {
            for dx in stride(from:-radius,through:radius,by:2) {values.append(Double(pixels[(y+dy)*width+x+dx]))}
        }
        let mean=values.reduce(0,+)/Double(values.count)
        let centered=values.map{$0-mean},norm=sqrt(centered.map{$0*$0}.reduce(0,+))
        guard norm>Double(values.count).squareRoot()*8 else{return nil}
        return centered.map{$0/norm}
    }
    func snappedEdge(near point: ARPoint) -> ARPoint {
        guard width>=3,height>=3,point.finite else{return point}
        let cx=Int(point.x*Double(width)),cy=Int(point.y*Double(height))
        guard cx>=0,cy>=0,cx<width,cy<height else{return point}
        var best=0.0,result=point
        for y in max(1,cy-5)...max(1,min(height-2,cy+5)) {
            for x in max(1,cx-5)...max(1,min(width-2,cx+5)) {
                let dx=Double(pixels[y*width+x+1])-Double(pixels[y*width+x-1])
                let dy=Double(pixels[(y+1)*width+x])-Double(pixels[(y-1)*width+x])
                let score=hypot(dx,dy)/(1+0.25*hypot(Double(x-cx),Double(y-cy)))
                if score>best {best=score;result=ARPoint(x:Double(x)/Double(width),y:Double(y)/Double(height))}
            }
        }
        return best>20 ? result : point
    }
}

nonisolated struct ARPatchTracker: Sendable {
    struct Feature: Sendable {
        var model: ARPoint
        var location: ARPoint
        var template: [Double]
    }
    var features: [Feature]
    var width: Int
    var height: Int
    init(reference: ARGrayImage,pairs: [ARPair]) {
        width=reference.width;height=reference.height
        features=pairs.compactMap { pair in
            guard let patch=reference.patch(x:Int(pair.image.x*Double(reference.width)),y:Int(pair.image.y*Double(reference.height))) else {return nil}
            return Feature(model:pair.model,location:pair.image,template:patch)
        }
    }
    mutating func track(_ image: ARGrayImage) throws -> (ARHomography,Int,Double) {
        guard image.width==width,image.height==height,features.count>=6 else {throw ARRegistrationError.insufficient}
        var updated=[Feature](),pairs=[ARPair]()
        for f in features {
            let cx=Int(f.location.x*Double(width)),cy=Int(f.location.y*Double(height))
            var candidates=[(Double,Int,Int)]()
            for dy in -14...14 {
                for dx in -14...14 {
                    let x=cx+dx,y=cy+dy
                    guard let patch=image.patch(x:x,y:y) else{continue}
                    let score=zip(patch,f.template).reduce(0.0){$0+$1.0*$1.1}
                    candidates.append((score,x,y))
                }
            }
            guard let best=candidates.max(by:{$0.0<$1.0}),best.0>0.84 else{continue}
            let alternate=candidates.filter{hypot(Double($0.1-best.1),Double($0.2-best.2))>4}.map{$0.0}.max() ?? 0
            guard best.0-alternate>0.025 else{continue}
            let p=ARPoint(x:Double(best.1)/Double(width),y:Double(best.2)/Double(height))
            updated.append(Feature(model:f.model,location:p,template:f.template))
            pairs.append(ARPair(model:f.model,image:p))
        }
        guard pairs.count>=6 else {throw ARRegistrationError.insufficient}
        let (h,error)=try ARHomography.validated(pairs,width:width,height:height)
        features=updated
        return (h,pairs.count,error)
    }
}
