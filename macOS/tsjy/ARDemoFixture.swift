import Foundation
import CoreGraphics

// Explicit synthetic teaching scene. Never used as an equipment recognition result.
nonisolated enum ARDemoFixture {
    static let features=[ARPoint(x:0.12,y:0.165),ARPoint(x:0.88,y:0.165),ARPoint(x:0.88,y:0.835),
                         ARPoint(x:0.12,y:0.835),ARPoint(x:0.5,y:0.276),ARPoint(x:0.724,y:0.5),
                         ARPoint(x:0.5,y:0.724),ARPoint(x:0.276,y:0.5)]
    static let names=["外框左上角","外框右上角","外框右下角","外框左下角","上方孔心","右侧孔心","下方孔心","左侧孔心"]
    static let transform=ARHomography(h:[0.76,0.06,0.06,-0.04,0.72,0.13,0.06,-0.04,1])
    static func image(shiftX: Double=0,shiftY: Double=0,textureSeed: UInt32=37)->CGImage? {
        let size=640
        guard let c=CGContext(data:nil,width:size,height:size,bitsPerComponent:8,bytesPerRow:0,
              space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else{return nil}
        c.setFillColor(CGColor(gray:0.10,alpha:1));c.fill(CGRect(x:0,y:0,width:size,height:size))
        c.translateBy(x:shiftX,y:-shiftY)
        var seed=textureSeed
        // Distinct texture across the model plane lets the real matcher demonstrate reacquisition.
        for _ in 0..<1400 {
            seed=1664525 &* seed &+ 1013904223;let x=Double(seed%500)/1000+0.25
            seed=1664525 &* seed &+ 1013904223;let y=Double(seed%580)/1000+0.21
            guard let p=transform.project(ARPoint(x:x,y:y)) else{continue}
            seed=1664525 &* seed &+ 1013904223;let radius=Double(seed%7)+2
            c.setFillColor(CGColor(gray:Double(seed%170)/255+0.2,alpha:1))
            c.fillEllipse(in:CGRect(x:p.x*640,y:(1-p.y)*640,width:radius,height:radius))
        }
        c.setStrokeColor(CGColor(gray:0.95,alpha:1));c.setLineWidth(2.5)
        for contour in ARFixedPart.gripperMount.contours() {
            let points=contour.compactMap{transform.project($0)}.map{CGPoint(x:$0.x*640,y:(1-$0.y)*640)}
            c.beginPath();c.addLines(between:points);c.strokePath()
        }
        return c.makeImage()
    }
}
