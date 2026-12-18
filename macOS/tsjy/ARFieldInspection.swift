import CoreGraphics
import Foundation

// Coordinates are pixels, origin at top left. The mesh is relative to the tool, in mm.
// No conversion from these hypotheses to the remote control or manual homography.
nonisolated struct ARGripperMesh: Decodable, Sendable {
    struct Part: Decodable, Sendable {
        var id: String
        var name: String
        var vertices: [[Double]]
        var triangles: [[Int]]
    }
    var parts: [Part]
    var drawing: String
    var sha256: [String: String]

    static func read(_ url: URL?) throws -> Self {
        guard let url else { throw ARFieldError.model }
        let m = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        let ids = Set(m.parts.map(\.id))
        guard m.drawing == "DEMO-GRIP", ids.count == 14,
            ids.isSuperset(of: ["draw_seat_L", "draw_seat_R", "draw_arm_L", "draw_arm_R", "draw_head"]),
            m.parts.allSatisfy({ p in
                p.vertices.count >= 3
                    && p.vertices.allSatisfy {
                        $0.count == 3 && $0.allSatisfy { $0.isFinite && abs($0) < 10000 }
                    }
                    && p.triangles.allSatisfy { t in t.count == 3 && t.allSatisfy { p.vertices.indices.contains($0) } }
            })
        else { throw ARFieldError.model }
        return m
    }

    // Read the outer rail of the near side from the two actual seat meshes. Keep the
    // centre gap. The observed dark spots have no known counterparts in this mesh.
    func rails() throws -> [[ARPoint]] {
        try ["draw_seat_L", "draw_seat_R"].map { id in
            guard let vertices = parts.first(where: { $0.id == id })?.vertices,
                let front = vertices.map({ $0[2] }).min()
            else { throw ARFieldError.model }
            let sorted = vertices.filter { abs($0[2] - front) < 0.1 }.sorted { $0[0] < $1[0] }
            guard sorted.count == 14 else { throw ARFieldError.model }
            return stride(from: 0, to: sorted.count, by: 2).map { i in
                let v = sorted[i][1] > sorted[i + 1][1] ? sorted[i] : sorted[i + 1]
                return ARPoint(x: v[0], y: v[1])
            }
        }
    }
}

nonisolated enum ARFieldError: Error, LocalizedError {
    case model, pixels, noEdge, noFit
    var errorDescription: String? {
        switch self {
        case .model: "举重钳三维数据缺失或不完整。"
        case .pixels: "画面过小或解码失败。请导入清晰原图。"
        case .noEdge: "未找到跨画面分布的橙色下弧边。请让抓取座居中、横向入镜，并减少遮挡。"
        case .noFit: "弧边可见范围不足以检验抓取座模型。未生成整体虚影。"
        }
    }
}

nonisolated struct ARFieldArch: Codable, Sendable {
    // y = a(x - x0)^2 + y0
    var a: Double
    var x0: Double
    var y0: Double
    func y(_ x: Double) -> Double { a * (x - x0) * (x - x0) + y0 }
}

nonisolated struct ARFieldPose: Codable, Sendable {
    var yaw: Double
    var pitch: Double
    var scale: Double
    var tx: Double
    var ty: Double
    var rms: Double
    var samples: Int
    var support: [Double] = []  // left arm, right arm, central head
    var checks: Int { support.filter { $0 >= 0.55 }.count }
    // Weak perspective. The near seat edge is z=2135 in this revision.
    func project(_ v: [Double]) -> ARPoint {
        let u = yaw * .pi / 180
        let p = pitch * .pi / 180
        let depth = (v[2] - 2135) * cos(u) - v[0] * sin(u)
        return ARPoint(
            x: tx + scale * (v[0] * cos(u) + (v[2] - 2135) * sin(u)),
            y: ty + scale * ((v[1] - 2475) * cos(p) - depth * sin(p)))
    }
    func outlines(_ model: ARGripperMesh) -> [[ARPoint]] {
        model.parts.map { part in ARReferenceMatcher.hull(part.vertices.map(project)) }
    }
}

nonisolated struct ARFieldResult: Codable, Sendable {
    var width: Int
    var height: Int
    var arch: ARFieldArch
    var measured: [ARPoint]
    var spots: [ARPoint]
    var tested: Int
    var nearCount: Int
    var supportHistogram: [Int]  // number of poses supported by 0 ... 3 held-out contours
    var first: ARFieldPose
    var alternative: ARFieldPose?
    var separation: Double?
    var fullOutlineSupported: Bool {
        first.checks == 3 && first.rms <= Double(width) * 0.004 && alternative == nil
    }
    var verdict: String {
        fullOutlineSupported ? "整体轮廓待人工核对" : "只定位到局部弧边，整体未通过"
    }
}

nonisolated struct ARFieldInspection {
    let w: Int
    let h: Int
    private let rgb: [UInt8]

    init(_ image: CGImage) throws {
        w = image.width
        h = image.height
        guard w >= 240, h >= 180, w <= 4096, h <= 4096 else { throw ARFieldError.pixels }
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let width = w
        let height = h
        let ok = data.withUnsafeMutableBytes { raw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let c = CGContext(
                    data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            else { return false }
            c.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { throw ARFieldError.pixels }
        rgb = data
    }

    private func orange(_ i: Int) -> Bool {
        let r = Int(rgb[i * 4])
        let g = Int(rgb[i * 4 + 1])
        let b = Int(rgb[i * 4 + 2])
        return r > 65 && r - g > 11 && g - b > 10 && b * 100 < r * 62 && (r - g) * 100 < 72 * (r - b)
    }
    private func dark(_ i: Int) -> Bool { rgb[i * 4] < 55 && rgb[i * 4 + 1] < 55 && rgb[i * 4 + 2] < 55 }

    // Find orange-to-dark transitions along each scan line. No fixed photo crop or
    // pixel coordinates. Keep at most one vote per column during robust fitting.
    private func edgeColumns() throws -> [[Int]] {
        let r = max(4, w / 90)
        var ends = [[Int]](repeating: [], count: w)
        var column = [Int](repeating: 0, count: h + 1)
        for x in 0..<w {
            if x % 128 == 0 { try Task.checkCancellation() }
            for y in 0..<h { column[y + 1] = column[y] + (orange(y * w + x) ? 1 : 0) }
            for i in r..<(h - r) where column[i] > column[i - 1] && column[i + 1] == column[i] {
                if 5 * (column[i] - column[i - r]) >= 4 * r && 5 * (column[i + r] - column[i]) <= r {
                    ends[x].append(i - 1)
                }
            }
        }
        return ends
    }

    private func arc(_ columns: [[Int]]) throws -> (ARFieldArch, [ARPoint]) {
        let width = Double(w)
        let band = max(3.0, width * 0.004)
        let usable = columns.indices.filter { !columns[$0].isEmpty && columns[$0].count <= 8 }
        let pts = usable.flatMap { x in columns[x].map { ARPoint(x: Double(x), y: Double($0)) } }
        guard usable.count > w / 5, let first = usable.first, let last = usable.last, last - first > w / 3 else {
            throw ARFieldError.noEdge
        }
        var seed: UInt64 = 314159
        func draw() -> ARPoint {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return pts[Int((seed >> 32) % UInt64(pts.count))]
        }
        var best: ARFieldArch?
        var high = 0
        let sparse = stride(from: 0, to: usable.count, by: max(1, usable.count / 240)).map { usable[$0] }
        for _ in 0..<2400 {
            let p = draw()
            let q = draw()
            let r = draw()
            guard min(abs(q.x - p.x), abs(r.x - p.x), abs(r.x - q.x)) > width * 0.065 else { continue }
            let slope = (q.y - p.y) / (q.x - p.x)
            let a = ((r.y - p.y) / (r.x - p.x) - slope) / (r.x - q.x)
            guard (-2.5 ... -0.09).contains(a * width) else { continue }
            let x0 = (q.x + p.x - slope / a) / 2
            guard x0 > width * 0.1, x0 < width * 0.9 else { continue }
            let curve = ARFieldArch(a: a, x0: x0, y0: p.y - a * (p.x - x0) * (p.x - x0))
            var votes = 0
            for x in sparse {
                let y = curve.y(Double(x))
                if columns[x].contains(where: { abs(y - Double($0)) < band }) { votes += 1 }
            }
            if votes > high {
                high = votes
                best = curve
            }
        }
        guard var curve = best else { throw ARFieldError.noEdge }
        var measured = [ARPoint]()
        for pass in 0..<4 {
            measured = usable.compactMap { x -> ARPoint? in
                let y = curve.y(Double(x))
                guard let v = columns[x].min(by: { abs(Double($0) - y) < abs(Double($1) - y) }),
                    abs(Double(v) - y) < band
                else { return nil }
                return ARPoint(x: Double(x), y: Double(v))
            }
            guard measured.count > w / 5, let left = measured.first, let right = measured.last,
                right.x - left.x > width * 0.35, left.x < curve.x0 - width * 0.09, right.x > curve.x0 + width * 0.09
            else { throw ARFieldError.noEdge }
            if pass == 3 { break }
            // Refit quadratic with centered x and y to avoid solving ill-scaled normal equations.
            let n = Double(measured.count)
            var x = 0.0
            var xx = 0.0
            var xxx = 0.0
            var xxxx = 0.0
            var y = 0.0
            var xy = 0.0
            var xxy = 0.0
            for v in measured {
                let t = (v.x - curve.x0) / width
                let d = v.y - curve.y0
                x += t
                xx += t * t
                xxx += t * t * t
                xxxx += t * t * t * t
                y += d
                xy += t * d
                xxy += t * t * d
            }
            let aa = xxxx - xx * xx / n
            let ab = xxx - xx * x / n
            let bb = xx - x * x / n
            let ay = xxy - xx * y / n
            let by = xy - x * y / n
            let det = aa * bb - ab * ab
            guard abs(det) > 1e-10 else { throw ARFieldError.noEdge }
            let a = (ay * bb - by * ab) / det
            let b = (by * aa - ay * ab) / det
            guard (-2.5 ... -0.09).contains(a / width) else { throw ARFieldError.noEdge }
            curve = ARFieldArch(
                a: a / (width * width), x0: curve.x0 - width * b / (2 * a),
                y0: curve.y0 + (y - a * xx - b * x) / n - b * b / (4 * a))
        }
        return (curve, measured)
    }

    // Dark compact connected components with a predominantly orange surround.
    // They are reported as spots, never assigned fabricated CAD hole IDs.
    private func findSpots(_ curve: ARFieldArch) -> [ARPoint] {
        let bottom = min(h - 1, Int(curve.y0) + 1)
        let top = max(0, bottom - w / 3)
        guard bottom > top else { return [] }
        var visited = [Bool](repeating: false, count: w * (bottom - top + 1))
        var result = [ARPoint]()
        let minimum = max(3, w / 200)
        let maximum = max(10, w / 36)
        for y in top...bottom {
            for x in 0..<w {
                let i = y * w + x
                guard !visited[i - top * w], dark(i) else { continue }
                var stack = [i]
                var n = 0
                var sx = 0
                var sy = 0
                var x0 = x
                var x1 = x
                var y0 = y
                var y1 = y
                visited[i - top * w] = true
                while let j = stack.popLast() {
                    let a = j % w
                    let b = j / w
                    n += 1
                    sx += a
                    sy += b
                    x0 = min(x0, a)
                    x1 = max(x1, a)
                    y0 = min(y0, b)
                    y1 = max(y1, b)
                    for v in max(top, b - 1)...min(bottom, b + 1) {
                        for u in max(0, a - 1)...min(w - 1, a + 1) {
                            let k = v * w + u
                            if !visited[k - top * w], dark(k) {
                                visited[k - top * w] = true
                                stack.append(k)
                            }
                        }
                    }
                }
                let dx = x1 - x0 + 1
                let dy = y1 - y0 + 1
                let r = max(dx, dy)
                guard min(dx, dy) >= minimum, r <= maximum, Double(min(dx, dy)) >= Double(r) * 0.62, n * 2 >= dx * dy,
                    x0 >= r, x1 + r < w, y0 >= r, y1 + r < h, y0 > top, y1 < bottom
                else { continue }
                let c = ARPoint(x: Double(sx) / Double(n), y: Double(sy) / Double(n))
                let distance = curve.y(c.x) - c.y
                guard distance > Double(r), distance < Double(w) * 0.105 else { continue }
                var orangeCount = 0
                for v in (y0 - r)...(y1 + r) {
                    for u in (x0 - r)...(x1 + r) where orange(v * w + u) { orangeCount += 1 }
                }
                if Double(orangeCount) > Double((dx + 2 * r) * (dy + 2 * r)) * 0.72 { result.append(c) }
            }
        }
        return result.sorted { $0.x < $1.x }
    }

    private func luminance(_ x: Int, _ y: Int) -> Double {
        let i = 4 * (y * w + x)
        return Double(Int(rgb[i]) + 2 * Int(rgb[i + 1]) + Int(rgb[i + 2])) / 4
    }
    // Sample each independent projected silhouette. A hit needs a nearby edge with
    // the right normal. Off-frame and occluded samples provide no supporting evidence.
    func edgeSupport(_ outline: [ARPoint]) -> Double {
        guard outline.count > 2 else { return 0 }
        var hits = 0
        var count = 0
        let reach = max(2, w / 360)
        for i in outline.indices {
            let a = outline[i]
            let b = outline[(i + 1) % outline.count]
            let length = a.distance(to: b)
            if length < 0.1 { continue }
            let steps = max(1, Int(ceil(length / Double(max(2, w / 300)))))
            let nx = (b.y - a.y) / length
            let ny = (a.x - b.x) / length
            for j in 0..<steps {
                let f = (Double(j) + 0.5) / Double(steps)
                count += 1
                for k in -reach...reach {
                    let x = Int((a.x + f * (b.x - a.x) + Double(k) * nx).rounded())
                    let y = Int((a.y + f * (b.y - a.y) + Double(k) * ny).rounded())
                    guard x >= 2, y >= 2, x < w - 2, y < h - 2 else { continue }
                    let dx = luminance(x + 2, y) - luminance(x - 2, y)
                    let dy = luminance(x, y + 2) - luminance(x, y - 2)
                    let m = hypot(dx, dy)
                    if m >= 32 && abs(dx * nx + dy * ny) >= m * 0.9 {
                        hits += 1
                        break
                    }
                }
            }
        }
        return Double(hits) / Double(max(1, count))
    }

    private func search(_ model: ARGripperMesh, curve: ARFieldArch, measured: [ARPoint]) throws -> ARFieldResult {
        let rails = try model.rails()
        let width = Double(w)
        let span = rails[1].last!.x - rails[0].first!.x
        guard span > 1 else { throw ARFieldError.model }
        var rows = [Double](repeating: .nan, count: w)
        for p in measured { rows[Int(p.x)] = p.y }
        // Only sample values observed on the photo. A gap of at most three pixels
        // may be bridged at the same measured edge, never with the fitted parabola.
        let raw = rows
        for x in 3..<(w - 3) where rows[x].isNaN {
            for d in 1...3 where raw[x - d].isFinite || raw[x + d].isFinite {
                rows[x] = raw[x - d].isFinite ? raw[x - d] : raw[x + d]
                break
            }
        }
        var tried = 0
        var poses = [ARFieldPose]()
        // Search projected seat spans from 28 to 128 % of the image, 7 x 5 views,
        // and 11 horizontal offsets. Infer vertical offset only from measured rail pixels.
        for yaw in stride(from: -30, through: 30, by: 10) {
            let u = Double(yaw) * .pi / 180
            for pitch in stride(from: -30, through: 30, by: 15) {
                try Task.checkCancellation()
                let p = Double(pitch) * .pi / 180
                let lines = rails.map { rail in
                    rail.map { v in
                        ARPoint(x: v.x * cos(u), y: (v.y - 2475) * cos(p) + v.x * sin(u) * sin(p))
                    }
                }
                for percent in stride(from: 28, through: 128, by: 2) {
                    let scale = width * Double(percent) / 100 / (span * cos(u))
                    for offset in -5...5 {
                        tried += 1
                        let tx = curve.x0 + Double(offset) * width * 0.02
                        var sy = 0.0
                        var syy = 0.0
                        var n = 0
                        var valid = true
                        for line in lines {
                            let before = n
                            for j in 1..<line.count {
                                let a = line[j - 1]
                                let b = line[j]
                                for k in 0..<4 {
                                    let f = (Double(k) + 0.5) / 4
                                    let x = Int((tx + scale * (a.x + f * (b.x - a.x))).rounded())
                                    guard x >= 0, x < w, rows[x].isFinite else { continue }
                                    let d = rows[x] - scale * (a.y + f * (b.y - a.y))
                                    sy += d
                                    syy += d * d
                                    n += 1
                                }
                            }
                            if n - before < 14 {
                                valid = false
                                break
                            }
                        }
                        guard valid, n >= 34 else { continue }
                        let ty = sy / Double(n)
                        let rms = sqrt(max(0, syy / Double(n) - ty * ty))
                        poses.append(
                            ARFieldPose(
                                yaw: Double(yaw), pitch: Double(pitch), scale: scale,
                                tx: tx, ty: ty, rms: rms, samples: n))
                    }
                }
            }
        }
        poses.sort { a, b in a.rms == b.rms ? a.samples > b.samples : a.rms < b.rms }
        guard var first = poses.first else { throw ARFieldError.noFit }
        let checks = ["draw_arm_L", "draw_arm_R", "draw_head"].compactMap { id in model.parts.first { $0.id == id } }
        func scores(_ pose: ARFieldPose) -> [Double] {
            checks.map { edgeSupport(ARReferenceMatcher.hull($0.vertices.map(pose.project))) }
        }
        // The runner-up must move an independent structure by more than 5 % of the
        // frame width. Adjacent bins are not counted as distinct explanations.
        let near = poses.prefix(while: { $0.rms <= first.rms + max(1, width * 0.001) })
        let centers = checks.map { part in
            (0..<3).map { axis in
                part.vertices.reduce(0.0) { $0 + $1[axis] } / Double(part.vertices.count)
            }
        }
        var histogram = Array(repeating: 0, count: 4)
        var examined = [ARFieldPose]()
        for (index, pose) in near.enumerated() {
            if index % 16 == 0 { try Task.checkCancellation() }
            var measuredPose = pose
            measuredPose.support = scores(pose)
            histogram[measuredPose.checks] += 1
            examined.append(measuredPose)
        }
        // Held-out geometry can disambiguate a family of similar rail fits. If
        // no placement passes, show two diagnostic failures, never a confirmed pose.
        let supported = examined.filter { $0.checks == 3 && $0.rms <= width * 0.004 }
        let pool = supported.isEmpty ? examined : supported
        first = pool[0]
        var other: ARFieldPose?
        var delta: Double?
        for pose in pool.dropFirst() {
            let dist = centers.map { first.project($0).distance(to: pose.project($0)) }.max() ?? 0
            if dist > width * 0.05 {
                other = pose
                delta = dist
                break
            }
        }
        return ARFieldResult(
            width: w, height: h, arch: curve, measured: measured, spots: findSpots(curve), tested: tried,
            nearCount: near.count, supportHistogram: histogram, first: first, alternative: other, separation: delta)
    }

    func analyze(_ model: ARGripperMesh) throws -> ARFieldResult {
        let (curve, measured) = try arc(edgeColumns())
        try Task.checkCancellation()
        return try search(model, curve: curve, measured: measured)
    }
}
