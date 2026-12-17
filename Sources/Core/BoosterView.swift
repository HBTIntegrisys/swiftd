import SwiftUI

/// The scale that sets how many files download together.
struct BoosterView: View {
    @ObservedObject var engine: Engine

    private var locked: Bool { !engine.canChangeLimit }
    private var label: String { engine.limit == 1 ? "1 file at a time" : "\(engine.limit) files at once" }

    private var hint: String {
        if locked { return "Pause the download to change this." }
        guard engine.isPaused else { return "Drag to choose how many files download together." }
        let held = engine.items.filter { $0.status == .onHold }.count
        if held == 0 { return "Drag to change, then resume." }
        return "When you resume, the files at the top go first. \(held == 1 ? "1 started file waits on hold and carries" : "\(held) started files wait on hold and carry") on after."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Speed booster").fontWeight(.semibold)
                Spacer()
                Text(label).foregroundStyle(.secondary)
            }
            BoosterScale(value: engine.limit, range: Engine.limits, locked: locked) { engine.setLimit($0) }
                .accessibilityElement()
                .accessibilityLabel("Speed booster")
                .accessibilityValue(label)
                .accessibilityAdjustableAction { engine.setLimit(engine.limit + ($0 == .increment ? 1 : -1)) }
            Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct BoosterScale: View {
    var value: Int
    var range: ClosedRange<Int>
    var locked: Bool
    var change: (Int) -> Void
    @FocusState private var focused: Bool

    private let knob: CGFloat = 20

    var body: some View {
        GeometryReader { g in
            let width = g.size.width - knob, color = locked ? Color.secondary : Color.accentColor
            let x = { (n: Int) in knob / 2 + width * CGFloat(n - range.lowerBound) / CGFloat(range.count - 1) }
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.primary.opacity(0.12)).frame(width: width, height: 6).offset(x: knob / 2, y: 7)
                Capsule().fill(color).frame(width: x(value) - knob / 2, height: 6).offset(x: knob / 2, y: 7)
                ForEach(Array(range), id: \.self) { n in
                    Rectangle().fill(Color.primary.opacity(0.35)).frame(width: 1, height: 7).position(x: x(n), y: 26)
                    Text("\(n)").font(.callout).fontWeight(n == value ? .semibold : .regular)
                        .foregroundStyle(n == value ? .primary : .secondary).position(x: x(n), y: 40)
                }
                Circle().fill(Color(nsColor: .controlBackgroundColor))
                    .overlay(Circle().strokeBorder(color, lineWidth: 2))
                    .overlay(Circle().stroke(Color.accentColor.opacity(focused ? 0.4 : 0), lineWidth: 4))
                    .frame(width: knob, height: knob).position(x: x(value), y: 10)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                guard !locked else { return }
                let step = ((d.location.x - knob / 2) / width * CGFloat(range.count - 1)).rounded()
                change(min(max(Int(step) + range.lowerBound, range.lowerBound), range.upperBound))
            })
        }
        .frame(height: 50)
        .focusable(!locked)
        .focused($focused)
        .onMoveCommand { d in
            if d == .right || d == .up { change(value + 1) } else if d == .left || d == .down { change(value - 1) }
        }
        .animation(.easeOut(duration: 0.12), value: value)
    }
}
