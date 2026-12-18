import CoreGraphics
import Foundation

// A known 2D change to one photo is an algorithm check only. Withhold the shoe
// from the second detector, then compare projected points with the known warp.
nonisolated struct ARStructureTrial: Codable, Sendable {
    var rotationLeft: Double
    var scale: Double
    var estimatedLeft: Double
    var estimatedScale: Double
    var width: Int
    var height: Int
    var sourceCut: Int
    var anchors: [ARPoint]
    var projectedShoe: [ARPoint]
    var projectedOutlines: [[ARPoint]]
    var visibleSamples: Int
    var mean: Double
    var maximum: Double

    struct Frames: @unchecked Sendable {
        var masked: CGImage
        var reveal: CGImage
        var stats: ARStructureTrial
    }

    static func run(
        _ image: CGImage, sample: ARPhotoStructure,
        rotationLeft: Double = 12, scale: Double = 1.0
    ) throws -> Frames {
        let w = image.width
        let h = image.height
        guard w == sample.width, h == sample.height, scale > 0.5, scale < 1.8, abs(rotationLeft) <= 25,
            let minY = (sample.lip ?? sample.shoe).path.map(\.y).min()
        else { throw ARStructureFailure.image }
        let width = Int(Double(w) * 0.85)
        let height = Int(Double(h) * 0.87)
        let cut = min(h - 1, max(1, Int(minY - Double(h) * 0.032)))
        let angle = rotationLeft * Double.pi / 180
        func changed(mask: Bool) throws -> CGImage {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let c = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw ARStructureFailure.image }
            c.setFillColor(CGColor(gray: 0.075, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: width, height: height))
            c.translateBy(x: Double(width) / 2, y: Double(height) / 2)
            c.rotate(by: angle)
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: Double(-w) / 2, y: Double(-h) / 2)
            if mask { c.clip(to: CGRect(x: 0, y: h - cut, width: w, height: cut)) }
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let result = c.makeImage() else { throw ARStructureFailure.image }
            return result
        }
        let masked = try changed(mask: true)
        // Input is the withheld image alone. No access to the known rotation,
        // target points, complete image or the measured lower edge in anchors().
        let anchors = try ARStructureDetector(masked).anchors()
        let a = sample.housing[0]
        let b = sample.housing[1]
        let p = anchors[0]
        let q = anchors[1]
        let s = p.distance(to: q) / a.distance(to: b)
        let theta = atan2(q.y - p.y, q.x - p.x) - atan2(b.y - a.y, b.x - a.x)
        func recovered(_ point: ARPoint) -> ARPoint {
            let x = (point.x - a.x) * s
            let y = (point.y - a.y) * s
            return ARPoint(x: p.x + x * cos(theta) - y * sin(theta), y: p.y + x * sin(theta) + y * cos(theta))
        }
        func expected(_ point: ARPoint) -> ARPoint {
            let x = (point.x - Double(w) / 2) * scale
            let y = (point.y - Double(h) / 2) * scale
            return ARPoint(
                x: Double(width) / 2 + x * cos(angle) + y * sin(angle),
                y: Double(height) / 2 - x * sin(angle) + y * cos(angle))
        }
        let errors = sample.shoe.path.compactMap { point -> Double? in
            let truePoint = expected(point)
            guard (0..<Double(width)).contains(truePoint.x), (0..<Double(height)).contains(truePoint.y) else {
                return nil
            }
            return recovered(point).distance(to: truePoint)
        }
        guard errors.count > 10 else { throw ARStructureFailure.shoe }
        var outlines = (sample.left + sample.right).map { $0.path }
        outlines.append(sample.housing + [sample.housing[0]])
        if let lip = sample.lip { outlines.append(lip.path) }
        let result = ARStructureTrial(
            rotationLeft: rotationLeft, scale: scale, estimatedLeft: -theta * 180 / Double.pi, estimatedScale: s,
            width: width, height: height, sourceCut: cut, anchors: anchors,
            projectedShoe: sample.shoe.path.map(recovered),
            projectedOutlines: outlines.map { $0.map(recovered) }, visibleSamples: errors.count,
            mean: errors.reduce(0, +) / Double(errors.count), maximum: errors.max()!)
        return Frames(masked: masked, reveal: try changed(mask: false), stats: result)
    }
}
