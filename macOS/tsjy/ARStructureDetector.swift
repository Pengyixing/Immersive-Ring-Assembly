import CoreGraphics
import Foundation

// These image-space observations belong to the current photograph. They contain
// neither dimensions nor a drawing ID. Never use them as a machine pose.
nonisolated struct ARTrace: Codable, Sendable {
    var path: [ARPoint]
    var observations: [ARPoint]
    var support: Double
    var error: Double
}

nonisolated struct ARPhotoStructure: Codable, Sendable {
    var width: Int
    var height: Int
    var tilt: Double
    var center: ARPoint
    var housing: [ARPoint]
    var seamScores: [Double]
    var left: [ARTrace]
    var right: [ARTrace]
    var upper: ARTrace?
    var shoe: ARTrace
    var lip: ARTrace?
    var roof: ARTrace
    var offset: Double { center.x - Double(width) / 2 }
}

nonisolated enum ARStructureFailure: LocalizedError {
    case image, arms, housing, shoe
    var errorDescription: String? {
        switch self {
        case .image: "照片太小或无法读取。"
        case .arms: "两侧斜臂的成对边缘不够清晰。保留原图，不推算总成位置。"
        case .housing: "斜臂之间没有找到足够清晰的中央箱体上缘。"
        case .shoe: "下方弧板缺少连续的边缘证据，未生成总成轮廓。"
        }
    }
}

nonisolated struct ARStructureDetector {
    private typealias P = ARPoint
    private struct Line {
        var a: Double
        var b: Double
        var angle: Double { atan(a) * 180 / .pi }
        func y(_ x: Double) -> Double { a * x + b }
        func cross(_ l: Line) -> P {
            let x = (l.b - b) / (a - l.a)
            return P(x: x, y: y(x))
        }
        static func fit(_ points: [P]) -> Line? {
            guard points.count >= 6 else { return nil }
            let n = Double(points.count)
            var sx = 0.0
            var sy = 0.0
            var xx = 0.0
            var xy = 0.0
            for p in points {
                sx += p.x
                sy += p.y
                xx += p.x * p.x
                xy += p.x * p.y
            }
            let d = xx - sx * sx / n
            guard d > 0.0001 else { return nil }
            let a = (xy - sx * sy / n) / d
            return Line(a: a, b: (sy - a * sx) / n)
        }
    }
    private struct Arm {
        var top: Line
        var low: Line
        var quality: Double
        var angle: Double { (top.angle + low.angle) / 2 }
    }
    private struct Basis {
        var origin: P
        var c: Double
        var s: Double
        var unit: Double
        func local(_ p: P) -> P {
            let x = (p.x - origin.x) / unit
            let y = (p.y - origin.y) / unit
            return P(x: c * x + s * y, y: c * y - s * x)
        }
        func pixel(_ p: P) -> P {
            P(x: origin.x + unit * (c * p.x - s * p.y), y: origin.y + unit * (s * p.x + c * p.y))
        }
        func local(_ line: Line) -> Line {
            let p = local(P(x: 0, y: line.b))
            let q = local(P(x: unit, y: line.y(unit)))
            let a = (q.y - p.y) / (q.x - p.x)
            return Line(a: a, b: p.y - a * p.x)
        }
    }
    private struct Curve {
        var a: Double
        var b: Double
        var c: Double
        func y(_ x: Double) -> Double { (a * x + b) * x + c }
        static func fit(_ pts: [P]) -> Curve? {
            guard pts.count >= 3 else { return nil }
            var x = 0.0
            var xx = 0.0
            var xxx = 0.0
            var xxxx = 0.0
            var y = 0.0
            var xy = 0.0
            var xxy = 0.0
            for p in pts {
                let u = p.x
                let v = p.y
                x += u
                xx += u * u
                xxx += u * u * u
                xxxx += u * u * u * u
                y += v
                xy += u * v
                xxy += u * u * v
            }
            let n = Double(pts.count)
            let aa = xxxx - xx * xx / n
            let ab = xxx - xx * x / n
            let bb = xx - x * x / n
            let ay = xxy - xx * y / n
            let by = xy - x * y / n
            let d = aa * bb - ab * ab
            guard abs(d) > 1e-8 else { return nil }
            let a = (ay * bb - by * ab) / d
            let b = (by * aa - ay * ab) / d
            return Curve(a: a, b: b, c: (y - a * xx - b * x) / n)
        }
    }
    private let w: Int, h: Int
    private let up: [P], down: [P]
    private let rgba: [UInt8]

    init(_ image: CGImage) throws {
        let width = image.width
        let height = image.height
        guard width >= 300, height >= 200, width <= 3000, height <= 3000 else { throw ARStructureFailure.image }
        w = width
        h = height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let ok = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let profile = CGColorSpace(name: CGColorSpace.sRGB),
                let ctx = CGContext(
                    data: bytes.baseAddress, width: width, height: height,
                    bitsPerComponent: 8, bytesPerRow: width * 4, space: profile,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { throw ARStructureFailure.image }
        var rises = [P]()
        var falls = [P]()
        let radius = max(6, w / 110)
        var sums = [Int](repeating: 0, count: h + 1)
        // Adjacent scan columns contribute separate votes. Reject thin cable runs.
        for x in 0..<w {
            if x % 128 == 0 { try Task.checkCancellation() }
            for y in 0..<h {
                let i = (y * width + x) * 4
                let r = Int(data[i])
                let g = Int(data[i + 1])
                let b = Int(data[i + 2])
                let gold = r > 70 && r - g > 14 && g - b > 11 && b * 100 < r * 65 && g * 100 > r * 46
                sums[y + 1] = sums[y] + (gold ? 1 : 0)
            }
            for i in radius...(h - radius) {
                let before = sums[i] - sums[i - radius]
                let after = sums[i + radius] - sums[i]
                if before * 100 > 76 * radius, after * 100 < 24 * radius, sums[i] > sums[i - 1], sums[i] == sums[i + 1]
                {
                    falls.append(P(x: Double(x), y: Double(i - 1)))
                } else if after * 100 > 76 * radius, before * 100 < 24 * radius, sums[i] < sums[i + 1],
                    sums[i] == sums[i - 1]
                {
                    rises.append(P(x: Double(x), y: Double(i)))
                }
            }
        }
        up = rises
        down = falls
        rgba = data
    }

    // A sloped line must have broad support on its own side. Restricting the
    // vote to a line's outer span stops a long tangent to an arc dominating it.
    private func candidates(_ points: [P], left: Bool) -> [Line] {
        let width = Double(w)
        let middle = width * 0.5
        let eligible = points.filter { left ? $0.x < width * 0.48 : $0.x > width * 0.52 }
        let step = max(2, width / 340)
        var peaks = [(Int, Line)]()
        let count = Int((Double(h) + 2 * width) / step) + 6
        for d in 9...56 {
            let a = tan(Double(left ? d : -d) * .pi / 180)
            var hist = [Int](repeating: 0, count: count)
            for p in eligible {
                let i = Int(((p.y - a * (p.x - middle) + width) / step).rounded()) + 2
                if i >= 0 && i < count { hist[i] += 1 }
            }
            for i in 2..<(count - 2) where hist[i] >= hist[i - 1] && hist[i] > hist[i + 1] {
                let value = hist[i - 1] + hist[i] + hist[i + 1]
                guard value > w / 17 else { continue }
                peaks.append((value, Line(a: a, b: Double(i - 2) * step - width - a * middle)))
            }
        }
        var lines = [Line]()
        let mid = width * (left ? 0.17 : 0.83)
        for (_, initial) in peaks.sorted(by: { $0.0 > $1.0 }) {
            if lines.contains(where: { abs($0.angle - initial.angle) < 3 && abs($0.y(mid) - initial.y(mid)) < step * 3 }
            ) {
                continue
            }
            var line = initial
            for multiplier in [1.55, 1.15, 1.0] {
                let use = eligible.filter { abs(line.y($0.x) - $0.y) < step * multiplier }
                if let fit = Line.fit(use) { line = fit }
            }
            if lines.contains(where: { abs($0.angle - line.angle) < 3 && abs($0.y(mid) - line.y(mid)) < step * 2.5 }) {
                continue
            }
            lines.append(line)
            if lines.count >= 16 { break }
        }
        return lines
    }

    private func arms(left: Bool) -> [Arm] {
        let width = Double(w)
        let mid = width * (left ? 0.17 : 0.83)
        let tops = candidates(up, left: left)
        let bottoms = candidates(down, left: left)
        func evidence(_ line: Line, _ pts: [P]) -> Double {
            var last = -1.0
            var count = 0
            for p in pts where abs(p.x - mid) < width * 0.22 && p.x != last {
                if abs(line.y(p.x) - p.y) < max(3, width / 280) {
                    last = p.x
                    count += 1
                }
            }
            return Double(count) / width
        }
        let a = tops.map { evidence($0, up) }
        let b = bottoms.map { evidence($0, down) }
        var possible = [Arm]()
        for (i, top) in tops.enumerated() where a[i] > 0.065 {
            for (j, low) in bottoms.enumerated() where b[j] > 0.08 {
                let gap = (low.y(mid) - top.y(mid)) / width
                let deviation = abs(top.angle - low.angle)
                guard (0.047...0.24).contains(gap), deviation < 7 else { continue }
                possible.append(Arm(top: top, low: low, quality: a[i] + b[j] - deviation * 0.008))
            }
        }
        return possible.sorted { $0.quality > $1.quality }
    }

    private func pair() throws -> (Arm, Arm, Basis, Double) {
        let left = arms(left: true)
        let right = arms(left: false)
        let width = Double(w)
        var winner: (Arm, Arm, Basis, Double)?
        var best = 0.0
        for l in left {
            for r in right {
                let opening = l.angle - r.angle
                guard opening > 40, opening < 86 else { continue }
                let apex = l.low.cross(r.low)
                let upper = l.top.cross(r.top)
                let tilt = (l.angle + r.angle) / 2
                let theta = tilt * .pi / 180
                guard (0.20...0.80).contains(apex.x / width), (0.18...1.14).contains(apex.y / Double(h)) else {
                    continue
                }
                let unit = (apex.y - upper.y) * cos(theta) - (apex.x - upper.x) * sin(theta)
                guard (0.05...0.26).contains(unit / width) else { continue }
                let basis = Basis(origin: apex, c: cos(theta), s: sin(theta), unit: unit)
                let mismatch = abs(basis.local(upper).x)
                guard mismatch < 0.8 else { continue }
                let score = l.quality + r.quality - 0.12 * mismatch
                if score > best {
                    best = score
                    winner = (l, r, basis, tilt)
                }
            }
        }
        guard let winner else { throw ARStructureFailure.arms }
        return winner
    }

    // Keep one observation per original scan column and distinguish a dashed
    // interpolation across gaps from a run of actually supported pixels.
    private func trace(
        _ pts: [P], basis: Basis, from: Double, to: Double, tolerance: Double,
        segments: Int = 80, f: (Double) -> Double
    ) -> ARTrace {
        let path = (0...segments).map { i -> P in
            let x = from + (to - from) * Double(i) / Double(segments)
            return basis.pixel(P(x: x, y: f(x)))
        }
        var seen = [P]()
        var rss = 0.0
        var last = -10000.0
        for p in pts where p.x >= min(from, to) && p.x <= max(from, to) {
            let d = abs(p.y - f(p.x))
            if d < tolerance {
                let q = basis.pixel(p)
                guard abs(q.x - last) > 0.5 else { continue }
                last = q.x
                seen.append(q)
                rss += d * d
            }
        }
        let span = max(1, abs(path[0].x - path[segments].x))
        return ARTrace(
            path: path, observations: seen, support: min(1, Double(seen.count) / span),
            error: basis.unit * sqrt(rss / Double(max(1, seen.count))))
    }

    private func roof(_ pts: [P], _ basis: Basis) throws -> (Line, Double, Double, ARTrace) {
        let subset = pts.filter { abs($0.x) < 1.5 && (-3.4 ... -1.65).contains($0.y) }
        guard subset.count > Int(basis.unit * 0.6) else { throw ARStructureFailure.housing }
        var maxVotes = 0
        var best = Line(a: 0, b: 0)
        for d in -12...12 {
            let a = tan(Double(d) * .pi / 180)
            var bins = [Int](repeating: 0, count: 161)
            for p in subset {
                let i = Int(((p.y - a * p.x + 4) * 40).rounded())
                if i > 0 && i < 160 { bins[i] += 1 }
            }
            for i in 1..<160 {
                let score = bins[i - 1] + bins[i] + bins[i + 1]
                if score > maxVotes {
                    maxVotes = score
                    best = Line(a: a, b: Double(i) / 40 - 4)
                }
            }
        }
        for gap in [0.05, 0.036, 0.030] {
            let inliers = subset.filter { abs(best.y($0.x) - $0.y) < gap }
            if let fit = Line.fit(inliers) { best = fit }
        }
        let xs = subset.filter { abs(best.y($0.x) - $0.y) < 0.036 }.map(\.x).sorted()
        guard xs.count > Int(0.78 * basis.unit) else { throw ARStructureFailure.housing }
        let lo = xs[xs.count / 50]
        let hi = xs[xs.count - 1 - xs.count / 50]
        guard lo < -0.34, hi > 0.34, hi - lo > 1.05 else { throw ARStructureFailure.housing }
        let roof = trace(pts, basis: basis, from: lo, to: hi, tolerance: 0.036, segments: 1, f: best.y)
        return (best, lo, hi, roof)
    }

    private func arc(
        _ pts: [P], _ basis: Basis, center: ClosedRange<Double>, bend: ClosedRange<Double>,
        reference: Curve? = nil
    ) throws -> (Curve, ARTrace)? {
        let subset = pts.filter { p in
            guard abs(p.x) < 5.7 else { return false }
            if let reference { return (0.21...0.88).contains(reference.y(p.x) - p.y) }
            return p.y >= center.lowerBound + bend.lowerBound * p.x * p.x - 0.55
                && p.y <= center.upperBound + bend.upperBound * p.x * p.x + 0.55
        }
        guard subset.count > Int(basis.unit) else { return nil }
        var seed: UInt64 = 4397
        func draw() -> P {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return subset[Int((seed >> 32) % UInt64(subset.count))]
        }
        let sparse = stride(from: 0, to: subset.count, by: max(1, subset.count / 600)).map { subset[$0] }
        var best: Curve?
        var winning = 0
        for iteration in 0..<2100 {
            if iteration % 512 == 0 { try Task.checkCancellation() }
            let a = draw()
            let b = draw()
            let c = draw()
            guard min(abs(a.x - b.x), abs(a.x - c.x), abs(b.x - c.x)) > 0.55,
                let q = Curve.fit([a, b, c]), center.contains(q.c), bend.contains(q.a), abs(q.b) < 0.32
            else { continue }
            var score = 0
            for p in sparse where abs(q.y(p.x) - p.y) < 0.046 { score += 1 }
            if score > winning {
                winning = score
                best = q
            }
        }
        guard var curve = best else { return nil }
        for tolerance in [0.062, 0.05, 0.043, 0.04] {
            let inliers = subset.filter { abs(curve.y($0.x) - $0.y) < tolerance }
            if let fitted = Curve.fit(inliers) { curve = fitted }
        }
        let xs = subset.filter { abs(curve.y($0.x) - $0.y) < 0.052 }.map(\.x).sorted()
        guard bend.contains(curve.a), center.contains(curve.c), xs.count > Int(basis.unit * 1.2) else { return nil }
        let l = xs[xs.count / 50]
        let r = xs[xs.count - 1 - xs.count / 50]
        guard l < -0.75, r > 0.75, r - l > 3.5 else { return nil }
        let path = trace(subset, basis: basis, from: l, to: r, tolerance: 0.052, f: curve.y)
        guard path.support > 0.26 else { return nil }
        return (curve, path)
    }

    // Independent, opposite-polarity brightness seams are required on the
    // housing. A pair of tangents to a single painted arc must not pass this test.
    private struct Seam {
        var x: Double
        var k: Double
        var score: Double
        var top: P
        func atY(_ y: Double) -> Double { x + k * (y - top.y) }
    }
    private func seam(at seed: Double, side: Int, frame: Basis, line: Line) throws -> Seam {
        let delta = max(1.5, frame.unit * 0.013)
        var best = 0.0
        var found: Seam?
        var outer = [(Seam, Double)]()
        var inner = [(Seam, Double)]()
        for i in -Int(frame.unit * 0.48)...Int(frame.unit * 0.48) {
            let x = seed + Double(i) / frame.unit
            let top = P(x: x, y: line.y(x))
            for j in -11...11 {
                let k = Double(j) * 0.016
                let first = frame.pixel(top)
                let du = frame.c * delta
                let dv = frame.s * delta
                let dx = (frame.c * k - frame.s) * frame.unit
                let dy = (frame.s * k + frame.c) * frame.unit
                var energy = 0.0
                var hits = 0
                var cover = [0, 0, 0]
                var opposite = 0.0
                var oppHits = 0
                for n in 0..<60 {
                    let t = 0.065 + Double(n) / 100
                    let u = first.x + dx * t
                    let v = first.y + dy * t
                    let l = Int((u - du).rounded())
                    let r = Int((u + du).rounded())
                    let a = Int((v - dv).rounded())
                    let b = Int((v + dv).rounded())
                    guard l >= 0, r < w, a >= 0, a < h, b >= 0, b < h else { continue }
                    let p = (a * w + l) * 4
                    let q = (b * w + r) * 4
                    let change = side * (Int(rgba[p]) + 2 * Int(rgba[p + 1]) - Int(rgba[q]) - 2 * Int(rgba[q + 1])) / 3
                    energy += Double(min(65, max(0, change)))
                    if change > 24 {
                        hits += 1
                        cover[n / 20] += 1
                    }
                    if change < -24 { oppHits += 1 }
                    opposite += Double(min(65, max(0, -change)))
                }
                let score = energy / 60
                if hits >= 34, cover.allSatisfy({ $0 >= 6 }), score > 22 {
                    outer.append((Seam(x: x, k: k, score: Double(hits) / 60, top: top), score))
                }
                if oppHits >= 30, opposite / 60 > 20 {
                    inner.append((Seam(x: x, k: k, score: Double(oppHits) / 60, top: top), opposite / 60))
                }
            }
        }
        // The outside of a vertical flange has a parallel return edge of
        // opposite polarity towards the box. Never swap its inside and outside
        // simply because an occlusion changes the strongest isolated gradient.
        for (o, oe) in outer {
            for (i, ie) in inner {
                let gap = (o.x - i.x) * Double(side)
                guard (0.095...0.34).contains(gap), abs(o.k - i.k) < 0.075 else { continue }
                let score = oe + ie - 120 * abs(o.k - i.k)
                if score > best {
                    best = score
                    found = o
                }
            }
        }
        guard let found else { throw ARStructureFailure.housing }
        return found
    }
    private struct Features {
        var frame: Basis
        var left: Arm
        var right: Arm
        var tilt: Double
        var roofLine: Line
        var l: Seam
        var r: Seam
    }
    private func features() throws -> Features {
        let (left, right, frame, tilt) = try pair()
        try Task.checkCancellation()
        let (roofLine, lo, hi, _) = try roof(up.map(frame.local), frame)
        let l = try seam(at: lo, side: -1, frame: frame, line: roofLine)
        let r = try seam(at: hi, side: 1, frame: frame, line: roofLine)
        guard (1.15...3.25).contains(r.x - l.x), abs(l.k - r.k) < 0.14 else { throw ARStructureFailure.housing }
        return Features(frame: frame, left: left, right: right, tilt: tilt, roofLine: roofLine, l: l, r: r)
    }
    // The held-out test can call this function even if no lower shoe is visible.
    func anchors() throws -> [ARPoint] {
        let f = try features()
        return [f.frame.pixel(f.l.top), f.frame.pixel(f.r.top)]
    }
    func detect() throws -> ARPhotoStructure {
        let f = try features()
        let left = f.left
        let right = f.right
        let frame = f.frame
        let tilt = f.tilt
        let roofLine = f.roofLine
        let lo = f.l.x
        let hi = f.r.x
        let rises = up.map(frame.local)
        let falls = down.map(frame.local)
        let roofTrace = trace(rises, basis: frame, from: lo, to: hi, tolerance: 0.036, segments: 1, f: roofLine.y)
        let upper = try arc(falls, frame, center: (roofLine.b - 1.35)...(roofLine.b - 0.10), bend: -0.14 ... -0.024)
        guard let (bottom, shoe) = try arc(falls, frame, center: -0.70...0.45, bend: -0.085 ... -0.008)
        else { throw ARStructureFailure.shoe }
        let lip = try arc(
            rises, frame, center: (bottom.c - 0.85)...(bottom.c - 0.20), bend: -0.095 ... -0.005, reference: bottom)
        // Housing and small shoulder connections are suggested boundaries only.
        // Their ends are not solved from the scale of any other project.
        let leftX = lo
        let rightX = hi
        func shoulder(_ arm: Arm, side: Double, edge: Double) throws -> [ARTrace] {
            var traces = [ARTrace]()
            for lower in [false, true] {
                let line = frame.local(lower ? arm.low : arm.top)
                let source = lower ? falls : rises
                let region = source.filter { p in
                    let dx = (p.x - edge) * side
                    let dy = p.y - roofLine.y(p.x)
                    return dx > 0.04 && dx < 0.81 && (lower ? (0.78...1.6) : (0.06...0.49)).contains(dy)
                }
                let diffs = region.map { $0.y - roofLine.y($0.x) }.sorted()
                let gap = diffs.count > Int(0.13 * frame.unit) ? diffs[diffs.count / 2] : (lower ? 1.16 : 0.20)
                let ledge = Line(a: roofLine.a, b: roofLine.b + gap)
                let elbow = line.cross(ledge)
                guard elbow.finite, abs(elbow.x) < 4.0 else { throw ARStructureFailure.arms }
                let outer = source.filter { p in
                    side * (p.x - elbow.x) > 0 && abs(p.y - line.y(p.x)) < 0.052
                }.map(\.x).sorted()
                guard outer.count > Int(0.42 * frame.unit) else { throw ARStructureFailure.arms }
                let far = side < 0 ? outer[outer.count / 100] : outer[outer.count - 1 - outer.count / 100]
                guard abs(far - elbow.x) > 0.75 else { throw ARStructureFailure.arms }
                var armTrace = trace(
                    source, basis: frame, from: far, to: elbow.x, tolerance: 0.052, segments: 1, f: line.y)
                let seam = side < 0 ? f.l : f.r
                let end = seam.atY(ledge.y(edge))
                guard armTrace.support > 0.40 else { throw ARStructureFailure.arms }
                let step = trace(
                    source, basis: frame, from: elbow.x, to: end, tolerance: 0.045, segments: 1, f: ledge.y)
                armTrace.path.append(step.path[1])
                armTrace.observations.append(contentsOf: step.observations)
                traces.append(armTrace)
            }
            return traces
        }
        let l = try shoulder(left, side: -1, edge: leftX)
        let r = try shoulder(right, side: 1, edge: rightX)
        let boxTop = roofTrace.path
        let box = [boxTop[0], boxTop[1], r[1].path[2], l[1].path[2]]
        let center = P(x: box.map(\.x).reduce(0, +) / 4, y: box.map(\.y).reduce(0, +) / 4)
        return ARPhotoStructure(
            width: w, height: h, tilt: tilt, center: center, housing: box, seamScores: [f.l.score, f.r.score], left: l,
            right: r,
            upper: upper?.1, shoe: shoe, lip: lip?.1, roof: roofTrace)
    }
}
