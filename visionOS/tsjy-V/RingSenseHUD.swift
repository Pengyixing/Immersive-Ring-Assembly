import SwiftUI

/// Small, read-only instrument at the bottom of the field of view. All
/// actions, including opening this key legend, come from the controllers.
struct RingSenseHUD: View {
  let state: RingProjection
  private var hand: RingHand { state.sceneHand }
  private let mint = Color(red: 0.38, green: 0.95, blue: 0.82)
  private let amber = Color(red: 1, green: 0.78, blue: 0.38)
  private let red = Color(red: 1, green: 0.43, blue: 0.37)

  var body: some View {
    if state.controllerPractice, let clamp = state.sense.clamp {
      VStack(spacing: 8) {
        HStack(spacing: 10) {
          Label(clamp.driving ? "右手控钳" : "右手观察", systemImage: "gamecontroller.fill")
            .bold().foregroundStyle(clamp.driving ? mint : Color.cyan)
          Text("\(hand.ring.code) · \(hand.ring.filled.count)/\(hand.ring.count)")
          Text(hand.label).foregroundStyle(hand.paused ? amber : .white)
          Spacer(minLength: 4)
          if hand.assist { Text("辅助停靠").foregroundStyle(mint) }
          Text(clamp.driving ? "R3 观察" : "R3 控钳").foregroundStyle(.white.opacity(0.85))
        }.font(.callout.weight(.medium))
        if hand.atCart || hand.attached {
          let d = hand.delta
          HStack(spacing: 8) {
            gap("平移差", d.x * 1000, unit: "mm", tolerance: RingHand.translationBand * 1000)
            gap("伸缩差", d.y * 1000, unit: "mm", tolerance: RingHand.translationBand * 1000)
            gap("回转差", d.z, unit: "°", tolerance: RingHand.angularBand)
          }
        }
        HStack(spacing: 12) {
          if let hit = hand.proximity {
            let label = hand.cartWaiting ? "移开续送" : hit.blocked ? "接触限位" : "自动微调"
            Text(String(format: "%@ · %@ %.0f mm", label, hit.object, max(0, hit.gap) * 1000))
              .foregroundStyle(hit.intersecting ? red : amber).bold()
          } else {
            Text(state.manualFine || state.sense.leftPad.grip ? "微调" : "常速")
              .foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
          Text(prompt(clamp)).bold().foregroundStyle(hand.canAct ? mint : .white)
          if clamp.progress > 0 {
            ProgressView(value: clamp.progress).frame(width: 70).tint(mint)
          }
          Text(clamp.driving ? (clamp.showKeys ? "L3 收起" : "L3 按键") : "L3 面板")
            .foregroundStyle(.white.opacity(0.85))
        }.font(.callout)
        if clamp.driving && clamp.showKeys {
          Divider()
          Text("右摇杆  ↑ 前进  ↓ 后退  ← 逆时针  → 顺时针     R1 + ↑ 缩回  ↓ 伸出")
          Text("L1 微调    ○ 暂停 / 恢复    R1 + ○ 辅助停靠    按住 × 抓取 / 落位 / 叫片")
        }
      }
      .font(.callout).monospacedDigit().lineLimit(1).minimumScaleFactor(0.74)
      .padding(.horizontal, 20).padding(.vertical, 13).frame(width: 620)
      .background(Color(red: 0.052, green: 0.066, blue: 0.08).opacity(0.97),
                  in: RoundedRectangle(cornerRadius: 23))
      .allowsHitTesting(false)
    }
  }

  private func gap(_ name: String, _ value: Float, unit: String, tolerance: Float) -> some View {
    let number = abs(value) < (unit == "°" ? 0.005 : 0.5)
      ? (unit == "°" ? "0.00°" : "0 mm")
      : String(format: unit == "°" ? "%+.2f°" : "%+.0f mm", value)
    return HStack(spacing: 6) {
      Text(name).foregroundStyle(.white.opacity(0.80))
      Text(number).fontWeight(.semibold).foregroundStyle(abs(value) <= tolerance ? mint : .white)
    }.frame(maxWidth: .infinity).padding(.vertical, 5)
      .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
  }

  private func prompt(_ clamp: RingSenseClamp) -> String {
    if state.sense.waiting { return "松开按键，摇杆回中" }
    if state.sense.waitingForRight { return "松开 R3，右摇杆回中" }
    if !clamp.driving { return state.viewHint ?? "右摇杆转向 · 按住 R1 绕钳" }
    if hand.paused { return "按 ○ 恢复练习" }
    if hand.ring.done { return "整环已完成" }
    switch clamp.intent {
    case .driving(let jog): return jog.title
    case .holding: return hand.action
    case .unavailable: return "尚未就绪，请松开 ×"
    case .release: return "请松开 ×"
    case .centre: return "请松键并回中"
    case .stopped: return "已停，右摇杆回中"
    case .idle: break
    }
    if hand.canAct { return "按住 ×  " + hand.action }
    if hand.animating { return hand.cartWaiting ? "移开钳头后继续送片" : "交接中" }
    return "↑↓ 平移 · ←→ 回转 · R1 + ↑↓ 伸缩"
  }
}
