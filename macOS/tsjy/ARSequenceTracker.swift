import CoreGraphics
import Foundation

// All exposed coordinates are in the decoded frame (origin top left).
// Positive rotation appears clockwise. This transform cannot represent a 3-D pose.
nonisolated struct ARFrameMotion: Sendable {
    var a = 1.0, b = 0.0, tx = 0.0, ty = 0.0
    var scale: Double { hypot(a, b) }
    var degrees: Double { atan2(b, a) * 180 / .pi }
    func map(_ p: ARPoint) -> ARPoint { .init(x: a * p.x - b * p.y + tx, y: b * p.x + a * p.y + ty) }

    static func fit(_ matches: [ARFrameMatch]) -> Self? {
        guard matches.count >= 2 else { return nil }
        var x = 0.0
        var y = 0.0
        var u = 0.0
        var v = 0.0
        let n = Double(matches.count)
        for m in matches {
            x += m.ref.x
            y += m.ref.y
            u += m.observed.x
            v += m.observed.y
        }
        x /= n
        y /= n
        u /= n
        v /= n
        var dot = 0.0
        var cross = 0.0
        var d = 0.0
        for m in matches {
            let dx = m.ref.x - x
            let dy = m.ref.y - y
            let du = m.observed.x - u
            let dv = m.observed.y - v
            dot += dx * du + dy * dv
            cross += dx * dv - dy * du
            d += dx * dx + dy * dy
        }
        guard d > 1 else { return nil }
        let a = dot / d
        let b = cross / d
        guard (0.65...1.55).contains(hypot(a, b)) else { return nil }
        return Self(a: a, b: b, tx: u - a * x + b * y, ty: v - b * x - a * y)
    }
}

nonisolated struct ARFrameMatch: Sendable {
    enum Zone: Int, CaseIterable, Sendable { case left, center, right, shoe }
    let zone: Zone
    let ref: ARPoint
    let observed: ARPoint
    func residual(_ motion: ARFrameMotion) -> Double { motion.map(ref).distance(to: observed) }
}

nonisolated struct ARSequenceReading: Sendable {
    enum Status: String, Sendable {
        case searching = "寻找结构"
        case pending = "等待复核"
        case locked = "跟踪中"
        case predicted = "弧板推算"
        case unsupported = "弧板隐藏"
        case conflict = "弧板不同步"
        case lost = "跟踪丢失"
    }
    var status: Status
    var reason: String
    var motion: ARFrameMotion?
    var reference: ARPhotoStructure?
    var inliers: [ARFrameMatch] = []
    var shoeChecks: [ARFrameMatch] = []
    var rms: Double?
    var reseeded = false
    var inferred: Set<ARFrameMatch.Zone> = []
    var hidden: Set<ARFrameMatch.Zone> = []
    var canShare: Bool {
        status == .locked && motion != nil && reference != nil && groups == 3 && inferred.isEmpty && hidden.isEmpty
            && shoeChecks.count >= 3
    }
    var regionNote: String {
        var notes = [String]()
        for (zone, name) in [(ARFrameMatch.Zone.left, "左臂"), (.center, "箱体"), (.right, "右臂")] {
            if inferred.contains(zone) { notes.append(name + "推算") }
            if hidden.contains(zone) { notes.append(name + "隐藏") }
        }
        return notes.joined(separator: " · ")
    }
    var shoeVisible: Bool { status == .locked || status == .predicted }
    var groups: Int { Set(inliers.map(\.zone)).count }
    var angle: String {
        guard let motion else { return "—" }
        return String(format: "%@ %.2f°", motion.degrees < 0 ? "左转" : "右转", abs(motion.degrees))
    }
    var csv: String {
        func decimal(_ d: Double?) -> String {
            d.map { String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), $0) } ?? ""
        }
        let counts = [ARFrameMatch.Zone.left, .center, .right].map { z in
            String(inliers.filter { $0.zone == z }.count)
        }
        let fields =
            [status.rawValue, reason, regionNote, reseeded ? "1" : "0"] + counts + [
                String(shoeChecks.count), decimal(rms), decimal(motion?.degrees), decimal(motion?.scale),
                decimal(motion?.tx), decimal(motion?.ty),
            ]
        return fields.joined(separator: ",")
    }
    static let columns = "状态,原因,上部推算或隐藏,重新搜索,左臂内点,箱体内点,右臂内点,弧板同向点,上部拟合RMS_px,画面顺时针_deg,比例,平移x_px,平移y_px"
}

private nonisolated struct ARFrameTemplate: Sendable {
    typealias Zone = ARFrameMatch.Zone
    struct Site: Sendable {
        var zone: Zone
        var x: Int
        var y: Int
        var score: Double
    }
    let drawing: ARPhotoStructure
    let reference: ARGrayImage
    let unit: Double
    let sites: [Site]
    init(image: CGImage, gray: ARGrayImage) throws {
        let shape = try ARStructureDetector(image).detect()
        drawing = shape
        reference = gray
        let u = Double(image.width) / Double(gray.width)
        unit = u
        var points = [Site]()
        func collect(_ zone: Zone, _ polygon: [ARPoint]) throws {
            guard polygon.count >= 3 else { return }
            let poly = polygon.map { ARPoint(x: $0.x / u, y: $0.y / u) }
            let start = max(12, Int(poly.map(\.y).min()!))
            let end = min(gray.height - 13, Int(poly.map(\.y).max()!))
            guard start < end else { return }
            var candidates = [Site]()
            // Scan only the interiors of the three observed polygons and the lower strip.
            // A high minimum eigenvalue rejects long, ambiguous, straight edges.
            for y in stride(from: start, through: end, by: 3) {
                try Task.checkCancellation()
                var xs = [Double]()
                for i in poly.indices {
                    let p = poly[i]
                    let q = poly[(i + 1) % poly.count]
                    if (p.y > Double(y)) != (q.y > Double(y)) {
                        xs.append(p.x + (Double(y) - p.y) * (q.x - p.x) / (q.y - p.y))
                    }
                }
                xs.sort()
                for k in stride(from: 1, to: xs.count, by: 2) {
                    let x1 = max(12, Int(xs[k - 1]) + 3)
                    let x2 = min(gray.width - 13, Int(xs[k]) - 3)
                    guard x2 >= x1 else { continue }
                    for x in stride(from: x1, through: x2, by: 3) {
                        var xx = 0.0
                        var xy = 0.0
                        var yy = 0.0
                        for dy in -3...3 {
                            var j = (y + dy) * gray.width + x - 3
                            for _ in -3...3 {
                                let gx = Double(gray.pixels[j + 1]) - Double(gray.pixels[j - 1])
                                let gy = Double(gray.pixels[j + gray.width]) - Double(gray.pixels[j - gray.width])
                                xx += gx * gx
                                yy += gy * gy
                                xy += gx * gy
                                j += 1
                            }
                        }
                        let score = (xx + yy - hypot(xx - yy, 2 * xy)) * 0.5
                        if score > 2100 { candidates.append(.init(zone: zone, x: x, y: y, score: score)) }
                    }
                }
            }
            var keep = [Site]()
            for site in candidates.sorted(by: { $0.score > $1.score }) {
                guard
                    keep.allSatisfy({ s in
                        let dx = s.x - site.x
                        let dy = s.y - site.y
                        return dx * dx + dy * dy >= (zone == .shoe ? 625 : 324)
                    })
                else { continue }
                keep.append(site)
                if keep.count >= (zone == .shoe ? 14 : 10) { break }
            }
            points += keep
        }
        try collect(.left, shape.left[0].path + shape.left[1].path.reversed())
        try collect(.center, shape.housing)
        try collect(.right, shape.right[0].path + shape.right[1].path.reversed())
        if let lip = shape.lip { try collect(.shoe, lip.path + shape.shoe.path.reversed()) }
        guard points.filter({ $0.zone != .shoe }).count >= 7 else { throw ARStructureFailure.arms }
        sites = points
    }

    // Warp a small immutable reference patch into the expected orientation. The
    // previous frame provides a search centre only, never replacement pixels.
    func match(_ site: Site, _ g: ARGrayImage, _ seed: ARFrameMotion, radius: Int) -> ARFrameMatch? {
        let p = ARPoint(x: (Double(site.x) + 0.5) * unit, y: (Double(site.y) + 0.5) * unit)
        let expected = seed.map(p)
        let cx = Int((expected.x / unit - 0.5).rounded())
        let cy = Int((expected.y / unit - 0.5).rounded())
        let x0 = max(7, cx - radius)
        let x1 = min(g.width - 8, cx + radius)
        let y0 = max(7, cy - radius)
        let y1 = min(g.height - 8, cy + radius)
        guard x0 < x1, y0 < y1 else { return nil }
        let d = seed.a * seed.a + seed.b * seed.b
        var values = [Double]()
        var offsets = [Int]()
        for dy in stride(from: -6, through: 6, by: 2) {
            for dx in stride(from: -6, through: 6, by: 2) {
                let x = Double(site.x) + (seed.a * Double(dx) + seed.b * Double(dy)) / d
                let y = Double(site.y) + (seed.a * Double(dy) - seed.b * Double(dx)) / d
                let i = Int(x)
                let j = Int(y)
                guard x >= 0, y >= 0, i + 1 < g.width, j + 1 < g.height else { return nil }
                let k = j * g.width + i
                let fx = x - Double(i)
                let fy = y - Double(j)
                let v1 = Double(reference.pixels[k]) * (1 - fx) + Double(reference.pixels[k + 1]) * fx
                let v2 =
                    Double(reference.pixels[k + g.width]) * (1 - fx) + Double(reference.pixels[k + g.width + 1])
                    * fx
                values.append(v1 * (1 - fy) + v2 * fy)
                offsets.append(dy * g.width + dx)
            }
        }
        let n = Double(values.count)
        let mean = values.reduce(0, +) / n
        var norm = 0.0
        for i in values.indices {
            values[i] -= mean
            norm += values[i] * values[i]
        }
        guard norm > 49 * n else { return nil }
        let stride = x1 - x0 + 1
        var scores = [Double](repeating: -1, count: stride * (y1 - y0 + 1))
        var best = -1.0
        var bx = 0
        var by = 0
        g.pixels.withUnsafeBufferPointer { pixels in
            let data = pixels.baseAddress!
            offsets.withUnsafeBufferPointer { index in
                values.withUnsafeBufferPointer { weights in
                    for y in y0...y1 {
                        for x in x0...x1 {
                            let center = data + (y * g.width + x)
                            var sum = 0.0
                            var square = 0.0
                            var dot = 0.0
                            for i in 0..<49 {
                                let v = Double(center[index[i]])
                                sum += v
                                square += v * v
                                dot += weights[i] * v
                            }
                            let variance = square - sum * sum / n
                            guard variance > 36 * n else { continue }
                            let score = dot / sqrt(norm * variance)
                            scores[(y - y0) * stride + x - x0] = score
                            if score > best {
                                best = score
                                bx = x
                                by = y
                            }
                        }
                    }
                }
            }
        }
        guard best > 0.80, bx > x0, bx < x1, by > y0, by < y1 else { return nil }
        for y in y0...y1 {
            for x in x0...x1 where (x - bx) * (x - bx) + (y - by) * (y - by) > 16 {
                if scores[(y - y0) * stride + x - x0] > best - 0.045 { return nil }
            }
        }
        let k = (by - y0) * stride + bx - x0
        func peak(_ gap: Int) -> Double {
            let l = scores[k - gap]
            let r = scores[k + gap]
            return (r - l) * 0.5 / max(1e-9, 2 * best - l - r)
        }
        let observed = ARPoint(x: (Double(bx) + 0.5 + peak(1)) * unit, y: (Double(by) + 0.5 + peak(stride)) * unit)
        return ARFrameMatch(zone: site.zone, ref: p, observed: observed)
    }

    // Texture disappearance by itself does not prove an occluder. Require
    // locally flat pixels in most of the predicted strip before extrapolating.
    func uniformShoe(_ g: ARGrayImage, motion: ARFrameMotion) -> Bool {
        var checked = 0
        var uniform = 0
        for site in sites where site.zone == .shoe {
            let p = motion.map(.init(x: (Double(site.x) + 0.5) * unit, y: (Double(site.y) + 0.5) * unit))
            let x = Int(p.x / unit)
            let y = Int(p.y / unit)
            guard x >= 6, y >= 6, x + 6 < g.width, y + 6 < g.height else { continue }
            checked += 1
            if g.patch(x: x, y: y, radius: 6) == nil { uniform += 1 }
        }
        return checked >= 4 && uniform * 4 >= checked * 3
    }

    func matches(in gray: ARGrayImage, seed: ARFrameMotion, shoe: Bool) throws -> [ARFrameMatch] {
        var matches = [ARFrameMatch]()
        for site in sites where (site.zone == .shoe) == shoe {
            try Task.checkCancellation()
            if let m = match(site, gray, seed, radius: shoe ? 20 : 13) { matches.append(m) }
        }
        return matches
    }
}

// Value type so independent camera, local file and test sessions cannot share state.
nonisolated struct ARSequenceTracker: Sendable {
    private var base: ARFrameTemplate?
    private var last = ARFrameMotion()
    private var lastTime: Double?
    private var seen: [ARFrameMatch.Zone: Double] = [:]
    private var lastConfirmedShoe: Double?
    private var consecutive = 0
    private var lastAttempt = -Double.infinity

    // With at most 30 sites there are only 435 pairs. Enumerate separated
    // pairs deterministically, then least-squares refit the largest consensus.
    static func consensus(_ input: [ARFrameMatch], width: Double, unit: Double) -> (ARFrameMotion, [ARFrameMatch])?
    {
        let matches = input.filter { $0.zone != .shoe }
        guard matches.count >= 7 else { return nil }
        var best = [ARFrameMatch]()
        var bestError = Double.infinity
        let tolerance = unit * 1.9
        for i in matches.indices {
            for j in matches.indices where j > i {
                let p = matches[i]
                let q = matches[j]
                guard p.zone != q.zone, abs(p.ref.x - q.ref.x) > width * 0.22, let t = ARFrameMotion.fit([p, q])
                else { continue }
                let good = matches.filter { $0.residual(t) <= tolerance }
                if good.count < max(7, best.count) { continue }
                let error = good.reduce(0.0) { $0 + $1.residual(t) }
                if good.count > best.count || error < bestError {
                    best = good
                    bestError = error
                }
            }
        }
        guard let first = ARFrameMotion.fit(best) else { return nil }
        let group = matches.filter { $0.residual(first) <= tolerance }
        guard let refitted = ARFrameMotion.fit(group) else { return nil }
        let clean = group.filter { $0.residual(refitted) <= tolerance }
        let strong = Dictionary(grouping: clean, by: \.zone).filter { $0.value.count >= 2 }
        guard clean.count >= 7, strong.count >= 2, clean.count * 5 >= matches.count * 3,
            let x1 = clean.map(\.ref.x).min(), let x2 = clean.map(\.ref.x).max(), x2 - x1 > width * 0.28,
            let result = ARFrameMotion.fit(clean)
        else { return nil }
        // Do not force the motion of a contradictory third arm onto the rigid group.
        for (zone, votes) in Dictionary(grouping: matches, by: \.zone) where votes.count >= 3 {
            if clean.filter({ $0.zone == zone }).count * 2 < votes.count { return nil }
        }
        return (result, clean)
    }
    private mutating func lost(_ why: String) -> ARSequenceReading {
        consecutive = 0
        seen = [:]
        lastConfirmedShoe = nil
        return .init(status: base == nil ? .searching : .lost, reason: why)
    }
    mutating func process(_ image: CGImage, time: Double) throws -> ARSequenceReading {
        try Task.checkCancellation()
        guard time.isFinite, time >= 0, lastTime.map({ time > $0 }) ?? true else {
            return lost("时间戳重复或倒退，等待新帧")
        }
        if let base, image.width != base.drawing.width || image.height != base.drawing.height { self = Self() }
        if let previous = lastTime, time - previous > 0.8 {
            consecutive = 0
            lastConfirmedShoe = nil
            seen = [:]
        }
        lastTime = time
        guard image.width >= 300, image.height >= 200, max(image.width, image.height) <= 3000,
            let gray = ARGrayImage(image: image)
        else { return lost("尺寸或像素格式不支持") }
        if base == nil {
            guard time - lastAttempt >= 0.45 else { return lost("等待清晰的双臂、箱体和弧板") }
            lastAttempt = time
            do { base = try ARFrameTemplate(image: image, gray: gray) } catch let failure as ARStructureFailure {
                return lost(failure.errorDescription ?? "当前画面不能建立参考")
            }
            consecutive = 1
            return .init(status: .pending, reason: "已建立参考，等待下一帧独立验证")
        }
        guard let model = base else { return lost("缺少参考") }
        let shape = model.drawing
        func estimate(_ seed: ARFrameMotion) throws -> (ARFrameMotion, [ARFrameMatch])? {
            let votes = try model.matches(in: gray, seed: seed, shoe: false)
            return Self.consensus(votes, width: Double(shape.width), unit: model.unit)
        }
        var found = try estimate(last)
        var reset = false
        if found == nil, time - lastAttempt >= 0.22 {
            lastAttempt = time
            // Structural corners are only a search proposal after a large jump.
            // Reacquisition must pass the same original-texture check as every other frame.
            if let marks = try? ARStructureDetector(image).anchors(), marks.count == 2 {
                let hints = (0..<2).map {
                    ARFrameMatch(zone: .center, ref: shape.housing[$0], observed: marks[$0])
                }
                if let seed = ARFrameMotion.fit(hints) {
                    found = try estimate(seed)
                    reset = found != nil
                }
            }
            try Task.checkCancellation()
        }
        guard let (motion, good) = found else { return lost("分散的匹配点不足或移动不一致，已撤下全部轮廓") }
        if reset || abs(motion.degrees - last.degrees) > 5 || abs(motion.scale - last.scale) > 0.07 {
            consecutive = 0
            lastConfirmedShoe = nil
            seen = [:]
        }
        last = motion
        consecutive += 1
        let rms = sqrt(good.reduce(0.0) { $0 + pow($1.residual(motion), 2) } / Double(good.count))
        let matches = try model.matches(in: gray, seed: motion, shoe: true)
        let aligned = matches.filter { $0.residual(motion) <= 2.4 * model.unit }
        guard consecutive >= 2 else {
            return .init(
                status: .pending, reason: "重新找到参考，等待下一帧确认", inliers: good, shoeChecks: aligned, rms: rms,
                reseeded: reset)
        }
        var reading = ARSequenceReading(
            status: .unsupported, reason: "弧板缺乏独立支持，只保留上部", motion: motion,
            reference: shape, inliers: good, shoeChecks: aligned, rms: rms, reseeded: reset)
        for zone in [ARFrameMatch.Zone.left, .center, .right] {
            if good.filter({ $0.zone == zone }).count >= 2 {
                seen[zone] = time
            } else if let previous = seen[zone], time - previous <= 0.5 {
                reading.inferred.insert(zone)
            } else {
                reading.hidden.insert(zone)
            }
        }
        let span = (aligned.map(\.ref.x).max() ?? 0) - (aligned.map(\.ref.x).min() ?? 0)
        if matches.count - aligned.count >= 3 && aligned.count * 2 <= matches.count {
            reading.status = .conflict
            reading.reason = "弧板与双臂位移不符，停止推算弧板"
            lastConfirmedShoe = nil
        } else if aligned.count >= 3 && span >= Double(shape.width) * 0.22
            && aligned.count * 3 >= matches.count * 2
        {
            reading.status = .locked
            reading.reason = "弧板和上部的匹配点移动一致"
            lastConfirmedShoe = time
        } else if matches.isEmpty, let confirmed = lastConfirmedShoe, time - confirmed <= 0.5,
            model.uniformShoe(gray, motion: motion)
        {
            reading.status = .predicted
            reading.reason = "根据上部位置推算，最多显示 0.5 秒"
        } else {
            lastConfirmedShoe = nil
        }
        return reading
    }
}
