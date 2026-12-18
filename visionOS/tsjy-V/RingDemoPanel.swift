import SwiftUI

/// The playback controls stay independent of the draggable walk panel.
struct RingDemoPanel: View {
  @Bindable var state: RingProjection
  @Bindable var demo: RingAssemblyDemo
  private var ring: RingSession { demo.ring }
  private let mint = Color(red: 0.38, green: 0.95, blue: 0.82)
  private let gold = Color(red: 1, green: 0.77, blue: 0.35)

  private var pending: Bool { state.gestures.ticket != nil }
  var body: some View {
    VStack(spacing: 8) {
      HStack(spacing: 18) {
        if !demo.showAlignment { diagram }
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 10) {
            Text("自动拼装").font(.headline).foregroundStyle(mint)
            Text("·").foregroundStyle(.secondary)
            Text(ring.done ? "已合环" : "\(ring.code)  \(ring.kind)").font(.headline)
            Spacer()
            Text("已装 \(ring.filled.count) / \(ring.count) 片").monospacedDigit().foregroundStyle(
              .secondary)
            RingDemoPositionToggle(demo: demo)
            Button {
              if pending { state.usePanel() } else { state.requestHands() }
            } label: {
              Label(pending ? "取消启用" : "双手手势", systemImage: "hand.raised.fingers.spread.fill")
            }.tint(.teal).accessibilityIdentifier("ring.demo.hands")
          }
          Text(demo.timeline.lesson.title).font(.title2.bold())
          Text(demo.timeline.lesson.hint).font(.callout).lineLimit(1)
            .minimumScaleFactor(0.72).foregroundStyle(.white.opacity(0.9))
        }
      }
      if demo.showAlignment { RingDemoPositionCard(ring: ring) }
      HStack(spacing: 14) {
        Text(clock(demo.timeline.elapsed))
        Slider(
          value: Binding(get: { demo.timeline.elapsed }, set: { demo.seek($0) }),
          in: 0...RingDemoTimeline.duration, onEditingChanged: demo.scrub
        )
        .tint(mint).accessibilityLabel("整环演示进度")
        Text(clock(RingDemoTimeline.duration))
      }.font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(height: 32)
      HStack(spacing: 8) {
        Button {
          demo.toggle()
        } label: {
          Label(
            ring.done ? "重播" : demo.paused ? "继续" : "暂停",
            systemImage: ring.done
              ? "arrow.counterclockwise" : demo.paused ? "play.fill" : "pause.fill"
          )
          .frame(minWidth: 72)
        }.buttonStyle(.borderedProminent).tint(.teal).accessibilityIdentifier("ring.demo.toggle")
        Button {
          demo.jump(to: demo.timeline.index - 1)
        } label: {
          Image(systemName: "backward.end.fill")
        }.disabled(demo.timeline.index == 0).accessibilityLabel("上一片")
        Button {
          demo.jump(to: demo.timeline.index + 1)
        } label: {
          Image(systemName: "forward.end.fill")
        }.disabled(demo.timeline.index == RingSession.total - 1).accessibilityLabel("下一片")
        Menu {
          Button("从头播放") { demo.restart() }
          Button("跳到 K 块封顶") { demo.jump(to: RingSession.total - 1) }
          Divider()
          ForEach(RingDemoTimeline.order.indices, id: \.self) { i in
            Button("第 \(i+1) 片    \(RingDemoTimeline.order[i])") { demo.jump(to: i) }
          }
        } label: {
          Text("选片")
        }
        Menu {
          Picker("播放速度", selection: $demo.speed) {
            ForEach(RingAssemblyDemo.rates, id: \.self) { rate in
              Text("\(rate)×").tag(rate)
            }
          }
        } label: {
          Text("\(demo.speed)×").monospacedDigit()
        }.accessibilityLabel("播放速度")
        Toggle(isOn: $state.showWalk) {
          Label("漫游", systemImage: "figure.walk")
        }.toggleStyle(.button).tint(.blue)
          .accessibilityLabel("显示自由观察面板")
          .accessibilityIdentifier("ring.demo.navigation")
        Spacer(minLength: 0)
        Button("返回练习") { state.endDemo() }.accessibilityIdentifier("ring.demo.leave")
      }.font(.callout).lineLimit(1).minimumScaleFactor(0.8)
      viewpoints
      if pending || !state.gestures.notice.isEmpty {
        Text(pending ? "正在启用手部追踪…" : state.gestures.notice)
          .font(.callout).foregroundStyle(pending ? mint : gold)
      }
    }.padding(.horizontal, 20).padding(.vertical, 16).frame(width: 728)
      .background(.black.opacity(0.67), in: RoundedRectangle(cornerRadius: 32))
      .glassBackgroundEffect(in: RoundedRectangle(cornerRadius: 32))
  }

  // Give every station its own tap target. Re-tapping a detail intentionally
  // resolves the new target, so a segmented Picker is insufficient here.
  private var viewpoints: some View {
    HStack(spacing: 4) {
      ForEach(RingAssemblyDemo.Viewpoint.allCases, id: \.self) { option in
        let current = option == demo.viewpoint
        Button {
          state.selectDemoView(option)
        } label: {
          Text(option.rawValue).font(.callout.weight(.semibold))
            .lineLimit(1).minimumScaleFactor(0.78)
            .frame(minWidth: option == .guided ? 96 : 54, maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(current ? Color.black : .white)
            .background(current ? mint : Color.clear, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(option.description)
        .accessibilityAddTraits(current ? .isSelected : [])
        .accessibilityIdentifier("ring.demo.view.\(String(describing: option))")
      }
    }.padding(3).background(.white.opacity(0.09), in: Capsule())
  }

  private var diagram: some View {
    ZStack {
      ForEach(0..<RingSession.total, id: \.self) { i in
        let degrees = Double(RingSession.span(i))
        let installed = ring.filled.contains(i)
        let current = !ring.done && i == ring.selected && !installed
        Circle().trim(from: 0.004, to: degrees / 360 - 0.004)
          .stroke(
            installed ? mint : current ? gold : .white.opacity(0.21), lineWidth: current ? 10 : 7
          )
          .rotationEffect(.degrees(90 - Double(ring.degrees(i)) - degrees / 2)).padding(6)
      }
      if ring.done {
        Image(systemName: "checkmark").font(.title.bold()).foregroundStyle(mint)
      } else {
        Text(ring.code).font(.title3.bold()).foregroundStyle(ring.released ? mint : gold)
      }
    }.frame(width: 96, height: 96)
      .accessibilityLabel(ring.done ? "十片合环" : "当前块位 \(ring.code)")
  }
  private func clock(_ t: Double) -> String {
    String(format: "%02d:%02d", Int(t) / 60, Int(t) % 60)
  }
}
