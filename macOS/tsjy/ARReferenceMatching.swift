import CoreGraphics
import Foundation
import Vision

nonisolated struct ARTextureSample: Codable, Sendable {
    var point: ARPoint
    var values: [Double]
}

nonisolated struct ARReferenceProfile: Codable, Sendable {
    var version = 1
    var id = UUID().uuidString
    var name: String
    var part: ARFixedPart
    var modelID: String
    var createdAt = Date().timeIntervalSince1970
    var jpeg: Data
    var transform: ARHomography
    var pairs: [ARPair]
    var samples: [ARTextureSample]
    var isDemo: Bool

    static func onSurface(_ model: ARPoint, part: ARFixedPart) -> Bool {
        if part == .photoStructure { return false }
        let r = model.distance(to: ARPoint(x: 0.5, y: 0.5))
        if part == .gripperMount {
            return (0.12...0.88).contains(model.x) && (0.165...0.835).contains(model.y) && r >= 0.165
        }
        return r <= 0.44 && r >= 0.44 * part.innerMM / part.outerMM
    }

    static func make(
        image: CGImage, part: ARFixedPart, transform: ARHomography,
        pairs: [ARPair], name: String, isDemo: Bool
    ) throws -> Self {
        guard pairs.count >= 6, let reduced = ARImages.resize(image, maximum: 640),
            let gray = ARGrayImage(image: reduced), let jpeg = ARImages.jpeg(reduced),
            let inverse = transform.inverted()
        else { throw ARReferenceError.insufficientTexture }
        var samples = [ARTextureSample]()
        // Sample only inside the convex hull of the points on the confirmed rigid face.
        let hull = ARReferenceMatcher.hull(pairs.map(\.image))
        let step = 12
        for y in stride(from: 10, to: gray.height - 10, by: step) {
            for x in stride(from: 10, to: gray.width - 10, by: step) {
                let point = ARPoint(x: Double(x) / Double(gray.width), y: Double(y) / Double(gray.height))
                guard ARReferenceMatcher.contains(point, in: hull), let model = inverse.project(point),
                    Self.onSurface(model, part: part),
                    let patch = gray.patch(x: x, y: y)
                else { continue }
                samples.append(ARTextureSample(point: point, values: patch))
            }
        }
        // Evenly subsample the whole surface instead of taking only the first image rows.
        if samples.count > 64 {
            let all = samples
            samples = (0..<64).map { all[$0 * (all.count - 1) / 63] }
        }
        guard samples.count >= 16 else { throw ARReferenceError.insufficientTexture }
        let profile = Self(
            name: String(name.prefix(80)), part: part, modelID: part.modelID, jpeg: jpeg,
            transform: transform, pairs: pairs, samples: samples, isDemo: isDemo)
        try profile.validate()
        return profile
    }
    func sameFrame(_ image: CGImage) -> Bool {
        guard let reduced = ARImages.resize(image, maximum: 640) else { return false }
        return ARImages.jpeg(reduced) == jpeg
    }
    func validate() throws {
        func inside(_ p: ARPoint) -> Bool { p.finite && (0...1).contains(p.x) && (0...1).contains(p.y) }
        guard part != .photoStructure, version == 1, modelID == part.modelID, name.count <= 80, jpeg.count < 190_000,
            let image = ARImages.decode(jpeg), max(image.width, image.height) <= 640,
            transform.isBounded, let inverse = transform.inverted(), (6...100).contains(pairs.count),
            Set(pairs.map(\.model)).count == pairs.count, Set(pairs.map(\.image)).count == pairs.count,
            pairs.allSatisfy({ inside($0.model) && inside($0.image) }),
            let fit = try? ARHomography.validated(pairs, width: image.width, height: image.height).0,
            zip(fit.h, transform.h).allSatisfy({ abs($0 - $1) < 0.0001 }),
            Set(samples.map(\.point)).count == samples.count,
            (16...64).contains(samples.count),
            samples.allSatisfy({
                $0.point.finite && (0...1).contains($0.point.x) && (0...1).contains($0.point.y)
                    && $0.values.count == 81 && $0.values.allSatisfy(\.isFinite)
            })
        else { throw ARReferenceError.invalidProfile }
        let hull = ARReferenceMatcher.hull(pairs.map(\.image))
        for patch in samples {
            let norm = patch.values.reduce(0.0) { $0 + $1 * $1 }
            guard abs(norm - 1) < 0.001, abs(patch.values.reduce(0, +)) < 0.001,
                ARReferenceMatcher.contains(patch.point, in: hull),
                let p = inverse.project(patch.point), Self.onSurface(p, part: part)
            else { throw ARReferenceError.invalidProfile }
        }
    }
}

nonisolated enum ARReferenceError: Error, LocalizedError {
    case insufficientTexture, differentView, noMatch, invalidProfile, sameImage, differentSource
    var errorDescription: String? {
        switch self {
        case .insufficientTexture: "可用纹理不足。请放大部件，选取分散的刚性表面特征，再保存参考。"
        case .differentView: "画面比例与参考不同。请保持同一相机、相近视角和相同画面比例。"
        case .noMatch: "没有得到可靠的复定位。请靠近参考视角，或重新手动配对；未显示虚影。"
        case .invalidProfile: "参考文件中的点位或纹理与模型不符，请重新配对并保存。"
        case .sameImage: "当前画面就是学习用的原图。请换一张相近视角的新照片，或移动演示画面。"
        case .differentSource: "演示和现场参考不能混用，请切换到对应画面。"
        }
    }
}

nonisolated struct ARAutomaticMatch: Sendable {
    var transform: ARHomography
    var pairs: [ARPair]
    var matched: Int
    var total: Int
    var correlation: Double
}

nonisolated enum ARReferenceMatcher {
    static func locate(profile: ARReferenceProfile, in image: CGImage) throws -> ARAutomaticMatch {
        try profile.validate()
        guard let reference = ARImages.decode(profile.jpeg),
            abs(Double(reference.width) / Double(reference.height) - Double(image.width) / Double(image.height))
                < 0.015,
            let target = scaled(image, width: reference.width, height: reference.height),
            let gray = ARGrayImage(image: target)
        else { throw ARReferenceError.differentView }
        if profile.sameFrame(image) {
            throw ARReferenceError.sameImage
        }
        let handler = VNImageRequestHandler(cgImage: target, options: [:])
        let translation = VNTranslationalImageRegistrationRequest(targetedCGImage: reference, options: [:])
        let w = Double(reference.width)
        let h = Double(reference.height)
        var candidates = [ARHomography]()
        func translationMap(_ t: CGAffineTransform) -> ARHomography {
            ARHomography(h: [1, 0, Double(t.tx) / w, 0, 1, -Double(t.ty) / h, 0, 0, 1])
        }
        // Estimate motion on the object's own crop as well as on the full frame.
        // A moving gripper can occupy a minority of a stationary tunnel scene.
        let xs = profile.samples.map { $0.point.x * w }
        let ys = profile.samples.map { $0.point.y * h }
        let roi = CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
            .insetBy(dx: -12, dy: -12).integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
        if roi.width >= 48, roi.height >= 48, let src = reference.cropping(to: roi), let dst = target.cropping(to: roi)
        {
            let local = VNTranslationalImageRegistrationRequest(targetedCGImage: src, options: [:])
            if (try? VNImageRequestHandler(cgImage: dst, options: [:]).perform([local])) != nil,
                let t = local.results?.first?.alignmentTransform
            {
                candidates.append(translationMap(t))
            }
        }
        if (try? handler.perform([translation])) != nil, let t = translation.results?.first?.alignmentTransform {
            let translated = translationMap(t)
            candidates.append(translated)
            // Translation supplies a coarse initial alignment. Homography alone has a narrow basin.
            if let shifted = shifted(reference, dx: t.tx, dy: t.ty) {
                let request = VNHomographicImageRegistrationRequest(targetedCGImage: shifted, options: [:])
                if (try? handler.perform([request])) != nil, let m = request.results?.first?.warpTransform {
                    let pixel = ARHomography(h: [
                        Double(m[0][0]), Double(m[1][0]), Double(m[2][0]),
                        Double(m[0][1]), Double(m[1][1]), Double(m[2][1]), Double(m[0][2]), Double(m[1][2]),
                        Double(m[2][2]),
                    ])
                    let fromTop = ARHomography(h: [w, 0, 0, 0, -h, h, 0, 0, 1])
                    let toTop = ARHomography(h: [1 / w, 0, 0, 0, -1 / h, 1, 0, 0, 1])
                    candidates.append(toTop.composed(with: pixel).composed(with: fromTop).composed(with: translated))
                }
            }
        }
        let evaluated = candidates.compactMap { map -> (ARHomography, [ARTextureSample], Double)? in
            guard map.isBounded else { return nil }
            var matches = [ARTextureSample]()
            var scores = [Double]()
            for sample in profile.samples {
                guard let patch = warpedPatch(at: sample.point, map: map, image: gray) else { continue }
                let score = zip(patch, sample.values).reduce(0.0) { $0 + $1.0 * $1.1 }
                if score >= 0.82 {
                    matches.append(sample)
                    scores.append(score)
                }
            }
            // Multiple regions must agree; a single repeated hole or a small patch is insufficient.
            guard matches.count >= 12, Double(matches.count) / Double(profile.samples.count) >= 0.55,
                coveredRegions(matches, relativeTo: profile.samples) >= 3
            else { return nil }
            return (map, matches, scores.reduce(0, +) / Double(scores.count))
        }
        guard let best = evaluated.max(by: { $0.1.count < $1.1.count || ($0.1.count == $1.1.count && $0.2 < $1.2) })
        else {
            throw ARReferenceError.noMatch
        }
        let modelToCurrent = best.0.composed(with: profile.transform)
        guard modelToCurrent.isBounded else { throw ARReferenceError.noMatch }
        return ARAutomaticMatch(
            transform: modelToCurrent,
            pairs: profile.pairs.compactMap { pair in
                modelToCurrent.project(pair.model).map { ARPair(model: pair.model, image: $0) }
            },
            matched: best.1.count, total: profile.samples.count, correlation: best.2)
    }
    private static func scaled(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard let c = context(width, height) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return c.makeImage()
    }
    private static func shifted(_ image: CGImage, dx: CGFloat, dy: CGFloat) -> CGImage? {
        guard let c = context(image.width, image.height) else { return nil }
        c.setFillColor(CGColor(gray: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        c.draw(image, in: CGRect(x: dx, y: dy, width: CGFloat(image.width), height: CGFloat(image.height)))
        return c.makeImage()
    }
    private static func context(_ w: Int, _ h: Int) -> CGContext? {
        CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
    private static func warpedPatch(at point: ARPoint, map: ARHomography, image: ARGrayImage) -> [Double]? {
        var values = [Double]()
        for dy in stride(from: -8, through: 8, by: 2) {
            for dx in stride(from: -8, through: 8, by: 2) {
                let p = ARPoint(
                    x: point.x + Double(dx) / Double(image.width), y: point.y + Double(dy) / Double(image.height))
                guard let q = map.project(p) else { return nil }
                let x = q.x * Double(image.width)
                let y = q.y * Double(image.height)
                guard x >= 0, y >= 0, x < Double(image.width - 1), y < Double(image.height - 1) else { return nil }
                let ix = Int(x)
                let iy = Int(y)
                let fx = x - Double(ix)
                let fy = y - Double(iy)
                let i = iy * image.width + ix
                let top = Double(image.pixels[i]) * (1 - fx) + Double(image.pixels[i + 1]) * fx
                let bottom =
                    Double(image.pixels[i + image.width]) * (1 - fx) + Double(image.pixels[i + image.width + 1]) * fx
                values.append(top * (1 - fy) + bottom * fy)
            }
        }
        let mean = values.reduce(0, +) / Double(values.count)
        let centered = values.map { $0 - mean }
        let norm = sqrt(centered.reduce(0) { $0 + $1 * $1 })
        guard norm > sqrt(Double(values.count)) * 8 else { return nil }
        return centered.map { $0 / norm }
    }
    private static func coveredRegions(_ matched: [ARTextureSample], relativeTo all: [ARTextureSample]) -> Int {
        let xs = all.map { $0.point.x }
        let ys = all.map { $0.point.y }
        let mx = (xs.min()! + xs.max()!) / 2
        let my = (ys.min()! + ys.max()!) / 2
        return Set(matched.map { ($0.point.x < mx ? 0 : 1) + ($0.point.y < my ? 0 : 2) }).count
    }
    static func hull(_ points: [ARPoint]) -> [ARPoint] {
        let p = Array(Set(points)).sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard p.count >= 3 else { return [] }
        func cross(_ a: ARPoint, _ b: ARPoint, _ c: ARPoint) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        var lower = [ARPoint]()
        var upper = [ARPoint]()
        for q in p {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower.last!, q) <= 0 { lower.removeLast() }
            lower.append(q)
        }
        for q in p.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper.last!, q) <= 0 { upper.removeLast() }
            upper.append(q)
        }
        return Array(lower.dropLast()) + Array(upper.dropLast())
    }
    static func contains(_ p: ARPoint, in hull: [ARPoint]) -> Bool {
        guard hull.count >= 3 else { return false }
        for i in hull.indices {
            let a = hull[i]
            let b = hull[(i + 1) % hull.count]
            if (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) < 0 { return false }
        }
        return true
    }
}

nonisolated extension ARHomography {
    func composed(with rhs: Self) -> Self {
        guard h.count == 9, rhs.h.count == 9 else { return Self(h: []) }
        let result = (0..<9).map { i in (0..<3).reduce(0.0) { $0 + h[(i / 3) * 3 + $1] * rhs.h[$1 * 3 + i % 3] } }
        let scale = result[8]
        return Self(h: abs(scale) > 1e-10 ? result.map { $0 / scale } : result)
    }
    func inverted() -> Self? {
        guard h.count == 9 else { return nil }
        let a = h[0]
        let b = h[1]
        let c = h[2]
        let d = h[3]
        let e = h[4]
        let f = h[5]
        let g = h[6]
        let i = h[7]
        let j = h[8]
        let determinant = a * (e * j - f * i) - b * (d * j - f * g) + c * (d * i - e * g)
        guard abs(determinant) > 1e-10 else { return nil }
        return Self(
            h: [
                e * j - f * i, c * i - b * j, b * f - c * e, f * g - d * j, a * j - c * g, c * d - a * f, d * i - e * g,
                b * g - a * i, a * e - b * d,
            ].map { $0 / determinant })
    }
}
