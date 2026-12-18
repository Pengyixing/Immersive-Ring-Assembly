import SwiftUI

/// A movable status strip. Pinches come from HandTrackingProvider, independently
/// of gaze, the strip's position and whether the playback clock is currently running.
struct RingDemoHandsBar: View {
  let state: RingProjection
  let demo: RingAssemblyDemo
  private var input: RingDualInput { state.gestures }
  private var title: String {
    #if DEBUG && targetEnvironment(simulator)
      if RingHandTracking.demo { return "模拟手势" }
    #endif
    return "手势演示"
  }

  private var left: String {
    if let hint = state.viewHint { return hint }
    switch input.viewIntent {
    case .missing: return "未追踪"
    case .openFirst: return "请先张手"
    case .travel: return "漫游中 · 松手即停"
    case .orbitReady: return "左右移动绕钳"
    case .orbit(let amount): return amount > 0 ? "向右绕钳" : "向左绕钳"
    case .centred: return "移动手掌开始漫游"
    default: return "中指漫游 · 无名指绕钳"
    }
  }
  private var right: String {
    if demo.ring.done { return "已合环" }
    switch input.playbackStatus {
    case .missing: return "未追踪"
    case .openFirst: return "请先张手"
    case .release: return "请松开再捏合"
    case .ready, .holding: return demo.paused ? "捏中指 0.4 秒继续" : "捏中指 0.4 秒暂停"
    }
  }
  var body: some View {
    VStack(spacing: 9) {
      HStack(spacing: 10) {
        Text(title).foregroundStyle(.secondary)
        Text(demo.ring.code + " · " + demo.timeline.lesson.title)
        Spacer(minLength: 2)
        RingDemoPositionToggle(demo: demo)
        Button {
          state.gestures.reset()
          demo.toggle()
        } label: {
          Label(
            demo.ring.done ? "重播" : demo.paused ? "继续" : "暂停",
            systemImage: demo.ring.done
              ? "arrow.counterclockwise" : demo.paused ? "play.fill" : "pause.fill")
        }.tint(demo.paused ? .orange : .teal)
        Menu {
          ForEach(RingAssemblyDemo.Viewpoint.allCases, id: \.self) { option in
            Button(option.description) { state.selectDemoView(option) }
          }
        } label: {
          Text(demo.viewpoint.rawValue)
        }
        Button("切回面板") { state.usePanel() }.accessibilityIdentifier("ring.demo.hands.panel")
      }.font(.callout.bold())
      if demo.showAlignment { RingDemoPositionCard(ring: demo.ring) }
      HStack(spacing: 8) {
        channel("左手", left, Color(red: 0.47, green: 0.82, blue: 1))
        channel("右手", right, .mint)
      }
    }
    .lineLimit(1).minimumScaleFactor(0.78)
    .padding(.horizontal, 16).padding(.vertical, 12).frame(width: 680)
    .background(.black.opacity(0.66), in: RoundedRectangle(cornerRadius: 30))
    .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 30))
  }

  private func channel(_ side: String, _ value: String, _ color: Color) -> some View {
    HStack(spacing: 9) {
      Text(side).bold().foregroundStyle(color)
      Text(value)
    }.font(.callout).padding(.vertical, 9)
      .frame(maxWidth: .infinity)
      .background(color.opacity(0.12), in: Capsule())
  }
}

/// Placed briefly below the line of sight at pinch onset. No gaze target.
struct RingPlaybackHint: View {
  let state: RingProjection
  private var progress: Float {
    if case .holding(let f) = state.gestures.feedback { return f }
    return 1
  }
  private var pauses: Bool {
    switch state.gestures.feedback {
    case .paused: return true
    case .playing: return false
    default: return state.demo?.paused == false
    }
  }
  private var label: String {
    switch state.gestures.feedback {
    case .paused: return "已暂停"
    case .playing: return "继续播放"
    default: return pauses ? "暂停" : "继续"
    }
  }
  var body: some View {
    let color: Color = pauses ? .orange : .mint
    HStack(spacing: 10) {
      ZStack {
        Circle().stroke(.white.opacity(0.2), lineWidth: 3)
        Circle().trim(from: 0, to: CGFloat(progress))
          .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round))
          .rotationEffect(.degrees(-90))
        Image(systemName: pauses ? "pause.fill" : "play.fill").foregroundStyle(color)
      }.frame(width: 43, height: 43)
      Text(label).font(.system(size: 26, weight: .bold)).lineLimit(1)
    }.padding(.horizontal, 21).frame(height: 70)
      .background(.black.opacity(0.88), in: Capsule())
      .allowsHitTesting(false)
  }
}
