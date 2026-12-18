import SwiftUI
import simd

struct RingGestureHUD: View {
  @Bindable var state: RingProjection
  private let blue = Color(red: 0.46, green: 0.83, blue: 1)
  private let mint = Color(red: 0.36, green: 0.96, blue: 0.83)
  private let amber = Color(red: 1, green: 0.78, blue: 0.38)
  private var hand: RingHand { state.sceneHand }
  private var input: RingDualInput { state.gestures }
  private var title: String {
    #if DEBUG && targetEnvironment(simulator)
      if RingHandTracking.demo { return "双手回放 · 模拟输入" }
    #endif
    return "双手手势 · 离线"
  }

  var body: some View {
    VStack(spacing: 9) {
      HStack(spacing: 12) {
        Text(title).font(.headline).foregroundStyle(.secondary)
        Divider().frame(height: 19)
        Text(hand.ring.code + "  ·  " + hand.label).font(.headline).foregroundStyle(mint)
        Spacer(minLength: 0)
        Button("自动拼装") { state.beginDemo(keepHands: true) }.tint(.teal)
        Button(hand.paused ? "恢复" : "暂停") {
          input.reset()
          state.sceneHand.pause(!hand.paused)
        }.tint(hand.paused ? .teal : .red)
        Button("切回面板") { state.usePanel() }.accessibilityIdentifier("ring.hands.panel")
      }
      HStack(spacing: 10) {
        channel(true, color: blue, value: input.viewIntent)
        channel(false, color: mint, value: input.toolIntent)
      }
      HStack(spacing: 12) {
        if !hand.ring.done && (hand.atCart || hand.attached) {
          let d = hand.delta
          Text(
            String(
              format: "差值   平移 %+.0f mm    伸缩 %+.0f mm    回转 %+.2f°", d.x * 1000, d.y * 1000, d.z)
          )
          .foregroundStyle(hand.aligned ? mint : Color.white)
        } else {
          Text("已完成 \(hand.ring.filled.count) / \(hand.ring.count) 片")
        }
        Spacer(minLength: 0)
        if let alert = hand.proximity {
          let name = hand.cartWaiting ? "移开续送" : alert.blocked ? "接触限位" : "自动微调"
          Text(String(format: "%@ · %@ %.0f mm", name, alert.object, max(0, alert.gap) * 1000))
            .bold().foregroundStyle(
              alert.intersecting ? Color(red: 1, green: 0.43, blue: 0.37) : amber)
        } else {
          Text(state.manualFine ? "手动微调" : "松手即停").foregroundStyle(.secondary)
        }
      }.font(.caption.monospacedDigit()).padding(.horizontal, 5)
    }
    .lineLimit(1).minimumScaleFactor(0.74)
    .padding(.horizontal, 20).padding(.vertical, 14).frame(width: 678)
    .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 32))
    .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 32))
  }

  private func channel(_ left: Bool, color: Color, value: RingGesture.Intent) -> some View {
    let text = description(value)
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 10) {
        Text(left ? "左手 · 观察" : "右手 · 举重钳").bold().foregroundStyle(color)
        Spacer(minLength: 0)
        if case .confirm(let amount) = value {
          ProgressView(value: amount).frame(width: 62).tint(color)
        }
        Text(text).monospacedDigit()
      }.font(.callout)
      Text(hint(left)).font(.caption).foregroundStyle(.secondary)
    }.padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
      .background(color.opacity(0.105), in: RoundedRectangle(cornerRadius: 16))
  }

  private func hint(_ left: Bool) -> String {
    if hand.paused { return "恢复后张手，再重新捏合" }
    if left { return state.viewHint ?? "中指捏合移动 · 无名指捏合绕钳" }
    if hand.canAct { return "拇指与无名指捏住 0.8 秒 · " + hand.action }
    return "中指捏合 · 前后平移 上下伸缩 左右转"
  }

  private func description(_ value: RingGesture.Intent) -> String {
    if hand.paused { return "已暂停" }
    switch value {
    case .missing: return "未追踪"
    case .openFirst: return "请先张手"
    case .ready: return "就绪"
    case .centred: return "已捏合"
    case .orbitReady: return "左右绕钳"
    case .release, .handoff: return "请松手"
    case .notAligned: return "未就绪 · 请松手"
    case .confirm(let a): return "确认 \(Int(a*100))%"
    case .orbit(let v): return v > 0 ? "向右绕钳" : "向左绕钳"
    case .travel(let v):
      var direction = ""
      if v.x != 0 { direction += v.x > 0 ? "右" : "左" }
      if v.z != 0 { direction += v.z > 0 ? "前" : "后" }
      if v.y != 0 { direction += v.y > 0 ? "上" : "下" }
      return direction + "移 " + "\(Int(simd_length(v)*100))%"
    case .jog(let j, let speed): return j.title + " \(Int(speed*100))%"
    }
  }
}
