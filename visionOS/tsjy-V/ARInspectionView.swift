import SwiftUI
import Observation
import CoreGraphics

@MainActor @Observable
final class ARReviewState {
    private(set) var header: ARInspectionHeader?
    private(set) var image: CGImage?
    private(set) var receivedAt: TimeInterval = 0
    private var retiredSessions = [String]()
    func receive(_ packet: Data) {
        guard let (h,jpeg)=ARInspectionHeader.decode(packet),!retiredSessions.contains(h.sessionID) else{return}
        if let current=header {
            if h.sessionID==current.sessionID && h.sequence<=current.sequence {return}
        }
        guard let decoded=ARImages.decode(jpeg),decoded.width==h.width,decoded.height==h.height else{return}
        if let current=header,h.sessionID != current.sessionID {
            retiredSessions.append(current.sessionID);retiredSessions=Array(retiredSessions.suffix(16))
        }
        header=h;image=decoded;receivedAt=ProcessInfo.processInfo.systemUptime
    }
    func reset() {header=nil;image=nil;receivedAt=0;retiredSessions=[]}
    func expired(at now: TimeInterval) -> Bool {
        guard let h=header else{return true}
        let limit = h.alignmentMethod == "tracked-structure" ? 1.25 : 2.5
        return h.mode=="cleared" || (h.mode=="live" && now-receivedAt+h.ageAtSend>limit)
    }
    func visibleImage(at now: TimeInterval) -> CGImage? {
        // Live sequence contours are baked into JPEG pixels. Hiding only a
        // homography would leave the last accepted overlay on the headset.
        guard let h=header, h.mode != "cleared" else { return nil }
        if h.alignmentMethod == "tracked-structure" && expired(at:now) { return nil }
        return image
    }
}

struct ARInspectionCanvas: View {
    var image: CGImage?
    var part: ARFixedPart
    var transform: ARHomography?
    var opacity = 0.75
    var fill = false
    var points: [ARPoint] = []
    var modelMode = false
    var isCandidate = false
    var tap: ((ARPoint) -> Void)?
    var zoom: Double = 1
    var center = ARPoint(x:0.5,y:0.5)
    var body: some View {
        GeometryReader { geometry in
            let aspect=image.map{Double($0.width)/Double($0.height)} ?? 1
            let rect=Self.imageRect(in:geometry.size,aspect:aspect,zoom:zoom,center:center)
            ZStack(alignment:.topLeading) {
                Color.black
                if let image {
                    Image(decorative:image,scale:1).resizable().frame(width:rect.width,height:rect.height).position(x:rect.midX,y:rect.midY)
                }
                Canvas { context,_ in
                    context.clip(to:Path(rect))
                    func pixel(_ p: ARPoint)->CGPoint {CGPoint(x:rect.minX+p.x*rect.width,y:rect.minY+p.y*rect.height)}
                    if let transform {
                        var path=Path()
                        for contour in part.contours() {
                            let p=contour.compactMap{transform.project($0)}
                            guard p.count==contour.count else{continue}
                            path.move(to:pixel(p[0]));for q in p.dropFirst(){path.addLine(to:pixel(q))}
                        }
                        if fill {context.fill(path,with:.color(.cyan.opacity(opacity*0.15)),style:FillStyle(eoFill:true))}
                        context.stroke(path,with:.color((isCandidate ? Color.orange : Color.cyan).opacity(opacity)),style:StrokeStyle(lineWidth:2,dash:isCandidate ? [7,4]:[]))
                    }
                    for (i,p) in points.enumerated() {
                        let q=pixel(p)
                        context.fill(Path(ellipseIn:CGRect(x:q.x-5,y:q.y-5,width:10,height:10)),with:.color(.orange))
                        context.draw(Text("\(i+1)").font(.system(size:14,weight:.bold)).foregroundStyle(.orange),at:CGPoint(x:q.x+12,y:q.y-12))
                    }
                    if modelMode {
                        context.draw(Text("图纸端面 · 非整机三维").font(.caption).foregroundStyle(image == nil ? .white.opacity(0.7) : .black.opacity(0.7)),at:CGPoint(x:rect.midX,y:rect.minY+18))
                    }
                }
            }
            .frame(width:geometry.size.width,height:geometry.size.height,alignment:.topLeading)
            .clipped().contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { event in
                guard rect.contains(event.location) else{return}
                tap?(ARPoint(x:(event.location.x-rect.minX)/rect.width,y:(event.location.y-rect.minY)/rect.height))
            })
        }
    }
    static func imageRect(in size: CGSize,aspect: Double,zoom: Double=1,center: ARPoint=ARPoint(x:0.5,y:0.5))->CGRect {
        let w=min(size.width,size.height*aspect),h=w/aspect
        return CGRect(x:size.width/2-center.x*w*zoom,y:size.height/2-center.y*h*zoom,width:w*zoom,height:h*zoom)
    }
}

struct ARRemoteInspectionView: View {
    @Environment(\.openWindow) private var openRing
    var review: ARReviewState
    @State private var opacity = 0.8
    @State private var fill = false
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("设备 AR 对照",systemImage:"viewfinder").font(.title2.weight(.semibold))
                Spacer()
                Button("全沉浸与投射"){ openRing(id:"ringSpaceToolbar", value:"training") }
                Button("掌上拼装"){ openRing(id:"siteRing",value:"assembly") }
                Text("同帧检查画面 · 最高 2 帧/秒").font(.caption).foregroundStyle(.secondary)
            }
            TimelineView(.periodic(from:.now,by:0.5)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let stale=review.expired(at:now)
                VStack(alignment:.leading,spacing:10) {
                    if review.header?.alignmentMethod == "tracked-structure" && stale {
                        ContentUnavailableView("跟踪画面已超时",systemImage:"clock.badge.exclamationmark",
                            description:Text("整帧已隐藏，等待 Mac 返回新的复核画面。"))
                    } else if let h=review.header,let image=review.visibleImage(at:now) {
                        HStack {
                            Label(stale ? "画面已超时 · 叠加隐藏" : h.state,systemImage:stale ? "clock.badge.exclamationmark" : "viewfinder")
                                .foregroundStyle(stale ? .orange : .cyan)
                            Spacer()
                            Text(h.mode=="live" ? "局部跟踪" : "静态检查 · 非实时").font(.caption)
                        }
                        ARInspectionCanvas(image:image,part:h.part,transform:stale ? nil : h.transform,opacity:opacity,fill:fill)
                            .frame(minHeight:300,maxHeight:.infinity).clipShape(RoundedRectangle(cornerRadius:16))
                        Text(h.alignmentMethod=="observed-edge" ? "举重钳 · 局部观察" : h.part.title).font(.headline)
                        Text(h.note).font(.callout).foregroundStyle(.secondary)
                        Text(h.alignmentMethod=="observed-edge" ? "图纸第 82 页 · DEMO-GRIP · 总成位置未确认" : h.part.source).font(.caption).foregroundStyle(.secondary)
                    } else {
                        ContentUnavailableView("等待 Mac 共享 AR 检查",systemImage:"viewfinder",description:Text("在 Mac 打开「现场 AR」，确认图纸部件并配对特征，再开启共享。"))
                    }
                }
            }
            if review.header?.alignmentMethod != "observed-edge",review.header?.part != .photoStructure {
            HStack {
                Text("虚影透明度").font(.caption)
                Slider(value:$opacity,in:0.15...1).frame(maxWidth:220)
                Toggle("半透明填充",isOn:$fill)
                Spacer()
            }
            }
            Text("本画面仅供图像对照。没有相机标定，不输出毫米偏差。AR 检查不参与控制授权或实时视野判定。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
    }
}
