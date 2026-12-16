import SwiftUI

/// Monochrome dark palette. Green and red are used only for results and problems.
enum Theme {
    static let sidebar = Color(white: 0.075)
    static let main = Color(white: 0.035)
    static let raised = Color(white: 0.15)
    static let card = Color(white: 0.05)
    static let line = Color(white: 0.14)
    static let text = Color(white: 0.96)
    static let muted = Color(white: 0.62)
    static let tickOn = Color(white: 0.66)
    static let tickOff = Color(white: 0.2)
    static let good = Color(red: 0.2, green: 0.78, blue: 0.55)
    static let bad = Color(red: 0.98, green: 0.45, blue: 0.45)
}

struct DarkButtonStyle: ButtonStyle {
    var prominent = false
    var fullWidth = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, 12)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: prominent ? 36 : 30)
            .foregroundStyle(prominent ? Color.black : Theme.text)
            .background(prominent ? Color.white : Theme.raised,
                        in: RoundedRectangle(cornerRadius: prominent ? 18 : 8))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
            .contentShape(Rectangle())
    }
}

/// Selectable row used for the sidebar and the compression levels.
struct ChoiceRow: View {
    let title: String
    var icon: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                if let icon { Image(systemName: icon).frame(width: 16) }
                Text(title)
                Spacer(minLength: 0)
                if icon == nil && selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)) }
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(selected ? Theme.text : Theme.muted)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(selected ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Drop-down that looks like the workspace switcher: caption above, value in a bordered box.
struct MenuField<Value: Hashable & Identifiable & CaseIterable & RawRepresentable>: View
where Value.RawValue == String, Value.AllCases: RandomAccessCollection {
    let title: String
    @Binding var selection: Value

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 12)).foregroundStyle(Theme.muted)
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(Value.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                HStack {
                    Text(selection.rawValue).lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10)).foregroundStyle(Theme.muted)
                }
                .font(.system(size: 13))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .accessibilityLabel(title)
            .accessibilityValue(selection.rawValue)
        }
    }
}

/// 270° ring of ticks.
struct TickGauge: View {
    let value: Double

    var body: some View {
        Canvas { context, size in
            let count = 56
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let outer = min(size.width, size.height) / 2 - 2
            for i in 0..<count {
                let t = Double(i) / Double(count - 1)
                let angle = (135 + 270 * t) * .pi / 180
                var path = Path()
                path.move(to: CGPoint(x: center.x + cos(angle) * (outer - 22), y: center.y + sin(angle) * (outer - 22)))
                path.addLine(to: CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer))
                let on = value > 0 && t <= value
                context.stroke(path, with: .color(on ? Theme.tickOn : Theme.tickOff),
                               style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Row of thin vertical ticks filled up to `value`.
struct TickBar: View {
    let value: Double
    var height: CGFloat = 16

    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 5
            let count = max(Int(size.width / step), 1)
            for i in 0..<count {
                let on = value > 0 && (i == 0 || Double(i + 1) / Double(count) <= value)
                context.fill(Path(CGRect(x: CGFloat(i) * step, y: 0, width: 2, height: size.height)),
                             with: .color(on ? Theme.tickOn : Theme.tickOff))
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Logarithmic 1 MB … 4000 MB slider drawn with ticks.
struct SizeSlider: View {
    @Binding var megabytes: Double
    private let top = log(4000.0)

    var body: some View {
        TickBar(value: max(log(min(max(megabytes, 1), 4000)) / top, 0.001), height: 24)
            .overlay(MouseTrack { megabytes = Self.rounded(exp($0 * top)) })
            .accessibilityElement()
            .accessibilityLabel("Максимальный размер")
            .accessibilityValue("\(Int(megabytes)) мегабайт")
            .accessibilityAdjustableAction { direction in
                megabytes = min(max(megabytes + (direction == .increment ? 1 : -1), 1), 4000)
            }
    }

    /// Snap to readable numbers: 1 up to 20, 5 up to 100, 10 up to 500, then 100.
    private static func rounded(_ v: Double) -> Double {
        let step: Double = v < 20 ? 1 : v < 100 ? 5 : v < 500 ? 10 : 100
        return min(max((v / step).rounded() * step, 1), 4000)
    }
}

/// Reports the horizontal position (0…1) while the mouse is pressed. Plain AppKit events,
/// so dragging here never moves the window.
private struct MouseTrack: NSViewRepresentable {
    let onChange: (Double) -> Void

    func makeNSView(context: Context) -> TrackView { TrackView() }
    func updateNSView(_ view: TrackView, context: Context) {
        view.onChange = onChange
        view.isActive = context.environment.isEnabled
    }

    final class TrackView: NSView {
        var onChange: (Double) -> Void = { _ in }
        var isActive = true
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) { report(event) }
        override func mouseDragged(with event: NSEvent) { report(event) }
        private func report(_ event: NSEvent) {
            guard isActive, bounds.width > 0 else { return }
            onChange(min(max(convert(event.locationInWindow, from: nil).x / bounds.width, 0), 1))
        }
    }
}
