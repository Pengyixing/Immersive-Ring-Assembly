import Foundation

// Shared verbatim with the visionOS target. Coordinates: normalized, image top-left.
nonisolated struct ARPoint: Codable, Hashable, Sendable {
    var x: Double
    var y: Double
    func distance(to b: ARPoint) -> Double { hypot(x - b.x, y - b.y) }
    var finite: Bool { x.isFinite && y.isFinite }
}

nonisolated struct ARPair: Codable, Sendable {
    var model: ARPoint
    var image: ARPoint
}

nonisolated enum ARFixedPart: String, Codable, CaseIterable, Sendable {
    case gripperMount, tailFace, installedRing, photoStructure
    var title: String {
        switch self {
        case .photoStructure: "实拍结构轮廓 · 二维观察"
        case .gripperMount: "举重钳连接座端面 · 候选"
        case .tailFace: "盾尾壳体固定端面"
        case .installedRing: "已安装管片环端面"
        }
    }
    var outerMM: Double { self == .tailFace ? 6030 : 5800 }
    var innerMM: Double { self == .tailFace ? 5930 : 5000 }
    var source: String {
        if self == .photoStructure {return "轮廓来自当前照片，未绑定项目图纸或空间锚点。"}
        if self == .gripperMount {
            return "示例参考资料 · PDF 第82页 · 举重钳 DEMO-GRIP；端面轮廓按图示比例提取，非制造尺寸。现场外形需确认。"
        }
        return self == .tailFace
        ? "DEMO-RING 技术参数表 · 盾体：直径 6030 / 板厚 50 mm；内径 5930 由二者推算"
        : "DEMO-RING 技术参数表 · 管片概述：外径 5800 / 内径 5000 mm"
    }
    var modelID: String { self == .photoStructure ? "photo-structure-only" : "DEMO-RING-\(rawValue)-face-v1" }
    // An annular planar model only. No invented axial depth, holes or rib dimensions.
    func contours() -> [[ARPoint]] {
        if self == .photoStructure {return []}
        if self == .gripperMount {
            func circle(_ x: Double,_ y: Double,_ r: Double) -> [ARPoint] {
                (0...64).map { i in let a=Double(i)*2 * .pi/64;return ARPoint(x:x+r*cos(a),y:y+r*sin(a)) }
            }
            // Digitized from the central rectangular mounting-face projection on page 82.
            // Separate moving linkage, segment curvature and projecting ribs are excluded.
            return [[ARPoint(x:0.12,y:0.165),ARPoint(x:0.88,y:0.165),ARPoint(x:0.88,y:0.835),ARPoint(x:0.12,y:0.835),ARPoint(x:0.12,y:0.165)],
                circle(0.5,0.5,0.224),circle(0.5,0.5,0.206),circle(0.5,0.5,0.185),circle(0.5,0.5,0.156),
                circle(0.5,0.276,0.008),circle(0.724,0.5,0.008),circle(0.5,0.724,0.008),circle(0.276,0.5,0.008)]
        }
        return [0.44, 0.44 * innerMM / outerMM].map { r in
            (0...128).map { i in
                let angle = Double(i) * 2 * .pi / 128
                return ARPoint(x: 0.5 + r * cos(angle), y: 0.5 + r * sin(angle))
            }
        }
    }
}

nonisolated enum ARRegistrationError: Error, LocalizedError {
    case insufficient, degenerate, inconsistent, unbounded
    var errorDescription: String? {
        switch self {
        case .insufficient: "请配对至少 6 个分散的同平面特征点，最后一个用来独立复核。"
        case .degenerate: "特征过于集中、重复或接近共线，请扩大取点范围。"
        case .inconsistent: "复核点不吻合，请检查对应关系、端面与镜头畸变。"
        case .unbounded: "整体外推不稳定，请增加其他方向的特征，避免只选很小一段圆弧。"
        }
    }
}

nonisolated struct ARHomography: Codable, Sendable {
    var h: [Double] // row-major, h[8] == 1
    static let identity = ARHomography(h: [1,0,0, 0,1,0, 0,0,1])
    func project(_ p: ARPoint) -> ARPoint? {
        guard h.count == 9, h.allSatisfy(\.isFinite) else { return nil }
        let d = h[6] * p.x + h[7] * p.y + h[8]
        guard abs(d) > 1e-8 else { return nil }
        let q = ARPoint(x: (h[0]*p.x+h[1]*p.y+h[2])/d, y: (h[3]*p.x+h[4]*p.y+h[5])/d)
        return q.finite ? q : nil
    }
    static func solve(_ pairs: [ARPair]) throws -> Self {
        guard pairs.count >= 4, pairs.allSatisfy({ $0.model.finite && $0.image.finite }) else {
            throw ARRegistrationError.insufficient
        }
        // Normalize both domains before least squares to reduce conditioning problems.
        func normalization(_ pts: [ARPoint]) throws -> (ARPoint, Double) {
            let c = ARPoint(x: pts.map(\.x).reduce(0,+)/Double(pts.count), y: pts.map(\.y).reduce(0,+)/Double(pts.count))
            let spread = pts.map { $0.distance(to: c) }.reduce(0,+)/Double(pts.count)
            guard spread > 0.025 else { throw ARRegistrationError.degenerate }
            return (c, sqrt(2)/spread)
        }
        let (a, sa) = try normalization(pairs.map(\.model))
        let (b, sb) = try normalization(pairs.map(\.image))
        var normal = Array(repeating: Array(repeating: 0.0, count: 9), count: 8)
        for pair in pairs {
            let x=(pair.model.x-a.x)*sa, y=(pair.model.y-a.y)*sa
            let u=(pair.image.x-b.x)*sb, v=(pair.image.y-b.y)*sb
            for (row, rhs) in [([x,y,1,0,0,0,-u*x,-u*y],u), ([0,0,0,x,y,1,-v*x,-v*y],v)] {
                for i in 0..<8 {
                    for j in 0..<8 { normal[i][j] += row[i]*row[j] }
                    normal[i][8] += row[i]*rhs
                }
            }
        }
        for i in 0..<8 {
            let pivot=(i..<8).max { abs(normal[$0][i]) < abs(normal[$1][i]) }!
            guard abs(normal[pivot][i]) > 1e-7 else { throw ARRegistrationError.degenerate }
            normal.swapAt(i,pivot)
            let scale=normal[i][i]
            for j in i...8 { normal[i][j] /= scale }
            for k in 0..<8 where k != i {
                let f=normal[k][i]
                for j in i...8 { normal[k][j] -= f*normal[i][j] }
            }
        }
        let n = normal.map { $0[8] } + [1]
        func multiply(_ l: [Double], _ r: [Double]) -> [Double] {
            (0..<9).map { k in (0..<3).reduce(0.0) { $0+l[(k/3)*3+$1]*r[$1*3+k%3] } }
        }
        let h=multiply([1/sb,0,b.x, 0,1/sb,b.y, 0,0,1], multiply(n,[sa,0,-sa*a.x, 0,sa,-sa*a.y, 0,0,1]))
        guard abs(h[8]) > 1e-8 else { throw ARRegistrationError.degenerate }
        return Self(h: h.map { $0/h[8] })
    }
    static func validated(_ pairs: [ARPair], width: Int, height: Int) throws -> (Self, Double) {
        guard pairs.count >= 6 else { throw ARRegistrationError.insufficient }
        let candidate=try solve(Array(pairs.dropLast()))
        guard let check=candidate.project(pairs.last!.model) else { throw ARRegistrationError.unbounded }
        let last=pairs.last!.image
        let holdout=hypot((check.x-last.x)*Double(width), (check.y-last.y)*Double(height))
        guard holdout <= max(5, Double(max(width,height))*0.009) else { throw ARRegistrationError.inconsistent }
        let result=try solve(pairs)
        let errors=pairs.map { pair -> Double in
            guard let p=result.project(pair.model) else { return .infinity }
            return hypot((p.x-pair.image.x)*Double(width),(p.y-pair.image.y)*Double(height))
        }
        guard errors.max()! < max(5,Double(max(width,height))*0.009), result.isBounded else { throw ARRegistrationError.inconsistent }
        return (result,holdout)
    }
    var isBounded: Bool {
        guard h.count == 9 else { return false }
        let corners=[ARPoint(x:0,y:0),ARPoint(x:1,y:0),ARPoint(x:1,y:1),ARPoint(x:0,y:1)]
        let ds=corners.map { h[6]*$0.x+h[7]*$0.y+h[8] }
        guard ds.allSatisfy({$0>0.02}) || ds.allSatisfy({$0 < -0.02}) else { return false }
        let q=corners.compactMap(project)
        guard q.count==4, q.allSatisfy({abs($0.x)<4 && abs($0.y)<4}) else { return false }
        let area=abs((0..<4).reduce(0.0) { $0+q[$1].x*q[($1+1)%4].y-q[($1+1)%4].x*q[$1].y })/2
        return area > 0.005 && area < 16
    }
}

nonisolated struct ARInspectionHeader: Codable, Sendable {
    var type = "arInspection"
    var version = 1
    var id = UUID().uuidString
    var sessionID: String
    var sequence: UInt64
    var sourceID: String
    var captureTime: Double
    var mode: String // photo, frozen, live, cleared
    var part: ARFixedPart
    var width: Int
    var height: Int
    var transform: ARHomography?
    var state: String
    var note: String
    var holdoutPixels: Double?
    var matchedFeatures: Int
    var opacity: Double
    var showFill: Bool
    var sourceProjection: String = "perspective-unrectified"
    var ageAtSend: Double = 0
    var alignmentMethod: String? = nil
    var referenceID: String? = nil
    var isSynthetic: Bool? = nil
    var valid: Bool {
        type == "arInspection" && version == 1 && width > 0 && height > 0 && width <= 1600 && height <= 1600
        && captureTime.isFinite && ageAtSend.isFinite && ageAtSend >= 0 && ageAtSend <= 86400
        && ["photo","frozen","live","cleared"].contains(mode) && opacity.isFinite && (0...1).contains(opacity)
        && note.count < 1000 && (transform == nil || transform!.isBounded)
        && (part != .photoStructure || (transform == nil && holdoutPixels == nil && matchedFeatures == 0
            && referenceID == nil && ((mode == "photo" && alignmentMethod == "photo-structure")
                || (mode == "live" && alignmentMethod == "tracked-structure" && sourceID == "camera-structure"
                    && sourceProjection == "inspection-frame" && isSynthetic == false && !showFill && opacity == 1)
                || mode == "cleared")))
        && (alignmentMethod != "photo-structure" || part == .photoStructure)
        && (alignmentMethod != "tracked-structure" || (part == .photoStructure && mode == "live"))
        && (alignmentMethod != "observed-edge" || (mode=="photo" && transform==nil && matchedFeatures==0))
    }
    func packet(jpeg: Data) throws -> Data {
        var data=try JSONEncoder().encode(self)
        data.append(10);data.append(jpeg);return data
    }
    static func decode(_ data: Data) -> (Self,Data)? {
        guard data.count <= 220_000, let i=data.prefix(20_000).firstIndex(of:10),
              let header=try? JSONDecoder().decode(Self.self,from:data.prefix(upTo:i)),header.valid else { return nil }
        let jpeg=Data(data.suffix(from:data.index(after:i)))
        guard jpeg.count>2,jpeg[0]==255,jpeg[1]==216 else { return nil }
        return (header,jpeg)
    }
}
