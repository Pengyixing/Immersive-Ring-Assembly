import SwiftUI

struct RingDemoPositionToggle: View {
  @Bindable var demo: RingAssemblyDemo
  var body: some View {
    Toggle(isOn: $demo.showAlignment) {
      Label("对位", systemImage: "scope")
    }
    .toggleStyle(.button).tint(.teal)
    .accessibilityLabel("管片位置与安装位对照")
    .accessibilityIdentifier("ring.demo.alignment")
  }
}

struct RingDemoPositionCard: View {
  let ring: RingSession
  private let mint = Color(red: 0.38, green: 0.95, blue: 0.82)
  private let amber = Color(red: 1, green: 0.77, blue: 0.35)
  private var seated: Bool { ring.time >= RingSession.seat || ring.done }
  private var slot: String {
    if ring.isKey { return "拱顶" }
    if ring.selected == 0 { return "环底" }
    let side = ring.roll > 0 ? "右" : "左"
    let magnitude = abs(ring.roll)
    return side + (magnitude > 90 ? "上" : magnitude < 60 ? "下" : "侧")
  }

  var body: some View {
    let sample = RingDemoAlignment(ring)
    HStack(spacing: 17) {
      dial(sample)
      VStack(spacing: 8) {
        HStack(spacing: 6) {
          Text(ring.code + " · " + slot).bold().foregroundStyle(mint)
          Text(ring.done ? "已合环" : seated ? "已到位" : ring.owner)
          Spacer(minLength: 2)
          if let gap = sample.pickupGap {
            Text(String(format: "钳头距孔 %.0f mm", gap * 1000)).foregroundStyle(amber)
          } else if seated {
            Label("中心孔已对齐", systemImage: "checkmark.circle.fill").foregroundStyle(mint)
          } else {
            Text(String(format: "距安装位 %.3f m", sample.distance))
          }
        }.font(.headline.monospacedDigit())
        Divider()
        Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 4) {
          GridRow {
            Text("中心孔").gridColumnAlignment(.leading)
            Text("当前").foregroundStyle(amber)
            Text("安装位").foregroundStyle(mint)
            Text("差值")
          }.font(.callout).foregroundStyle(.white.opacity(0.82))
          ForEach(0..<3, id: \.self) { axis in
            let offset = sample.delta[axis]
            GridRow {
              Text(["轴向 m", "半径 m", "回转 °"][axis]).foregroundStyle(.white.opacity(0.82))
              Text(value(sample.current[axis], axis)).bold().foregroundStyle(amber)
                .frame(maxWidth: .infinity, alignment: .trailing)
              Text(value(sample.target[axis], axis)).foregroundStyle(mint)
                .frame(maxWidth: .infinity, alignment: .trailing)
              Text(value(offset, axis, signed: true))
                .foregroundStyle(negligible(offset, axis) ? mint : .white)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
          }
        }.font(.body.monospacedDigit())
      }
    }
    .lineLimit(1).minimumScaleFactor(0.82)
    .padding(.horizontal, 16).padding(.vertical, 11)
    .background(.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 23))
  }

  private func negligible(_ number: Float, _ axis: Int) -> Bool {
    abs(number) < (axis == 2 ? 0.05 : 0.0005)
  }

  private func value(_ number: Float, _ axis: Int, signed: Bool = false) -> String {
    let zero = negligible(number, axis)
    let sign = signed && !zero ? "+" : ""
    return String(format: "%" + sign + (axis == 2 ? ".1f°" : ".3f"), zero ? 0 : number)
  }

  // View from the trolley towards the assembly plane. Positive rotation
  // places the panel to the observer's right, just as in the exercise.
  private func dial(_ sample: RingDemoAlignment) -> some View {
    let radius: CGFloat = 76
    let angle = Double(sample.current.z)
    return ZStack {
      Circle().fill(.white.opacity(0.035))
      ForEach(0..<RingSession.total, id: \.self) { index in
        let centre = Double(ring.degrees(index))
        let span = Double(RingSession.span(index))
        let selected = index == ring.selected
        let placed = ring.filled.contains(index)
        Circle().trim(from: 0.005, to: span / 360 - 0.005)
          .stroke(
            selected ? mint : placed ? mint.opacity(0.48) : .white.opacity(0.20),
            lineWidth: selected ? 10 : 6
          )
          .rotationEffect(.degrees(90 - centre - span / 2))
        Text(RingSession.codes[index]).font(.system(size: 16, weight: .bold))
          .foregroundStyle(selected ? mint : .white.opacity(placed ? 0.88 : 0.54))
          .offset(x: sin(centre * .pi / 180) * 55, y: cos(centre * .pi / 180) * 55)
      }
      if seated {
        Image(systemName: "checkmark.circle.fill").font(.title).foregroundStyle(mint)
      } else {
        // Reserve the annulus for the slot codes even at full extension.
        let reach: CGFloat = 35
        let length = reach * CGFloat(sample.current.y / RingSession.boreRadius)
        Circle().stroke(mint, lineWidth: 2).frame(width: 14, height: 14)
          .offset(y: reach).rotationEffect(.degrees(-Double(ring.roll)))
        Capsule().fill(amber).frame(width: 3, height: length)
          .offset(y: length * 0.5).rotationEffect(.degrees(-angle))
        Circle().fill(amber).frame(width: 11, height: 11)
          .overlay(Circle().stroke(.black.opacity(0.5), lineWidth: 1))
          .offset(y: length).rotationEffect(.degrees(-angle))
        Circle().fill(.white).frame(width: 8, height: 8)
      }
    }.frame(width: radius * 2, height: radius * 2).padding(6)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("从小车面向拼装环，" + ring.code + " 目标在" + slot)
  }
}
