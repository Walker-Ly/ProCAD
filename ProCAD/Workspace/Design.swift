import AppKit
import SwiftUI

enum Ink {
    static let canvas = Color(red: 0.064, green: 0.080, blue: 0.105)
    static let panel = Color(red: 0.092, green: 0.110, blue: 0.142)
    static let bar = Color(red: 0.112, green: 0.132, blue: 0.168)
    static let well = Color.white.opacity(0.052)
    static let stroke = Color.white.opacity(0.088)
    static let hint = Color(red: 0.62, green: 0.67, blue: 0.74)
    static let text = Color(red: 0.89, green: 0.92, blue: 0.97)
    static let blue = Color(red: 0.31, green: 0.70, blue: 1)
    static let active = Color(red: 0.10, green: 0.41, blue: 0.77)
    static let green = Color(red: 0.34, green: 0.83, blue: 0.66)
    static let amber = Color(red: 1, green: 0.69, blue: 0.33)
}
extension Finish {
    var swatch: Color { Color(.sRGB, red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z)) }
}
struct Separator: View {
    var vertical = false
    var body: some View {
        Ink.stroke.frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

struct ToolButton<Label: View>: View {
    var active: Bool = false
    var tip: String
    var action: () -> Void
    @ViewBuilder var label: () -> Label
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            label()
                .contentShape(Rectangle())
                .background(
                    RoundedRectangle(cornerRadius: 6).fill(
                        active ? Ink.active.opacity(0.38) : hovered && enabled ? Color.white.opacity(0.085) : .clear))
        }
        .buttonStyle(.plain)
        .foregroundStyle(active ? Ink.blue : Ink.text)
        .onHover { hovered = $0 }
        .help(tip)
        .accessibilityLabel(tip)
    }
}
struct Glyph: View {
    var icon: String
    var tip: String
    var active = false
    var size: CGFloat = 28
    var action: () -> Void
    var body: some View {
        ToolButton(active: active, tip: tip, action: action) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium)).frame(width: size, height: size)
        }
    }
}
struct SectionTag: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size: 10, weight: .semibold)).tracking(1.05).foregroundStyle(Ink.hint)
    }
}
struct SurfacePanel: ViewModifier {
    func body(content: Content) -> some View {
        content.background(RoundedRectangle(cornerRadius: 10).fill(Ink.panel.opacity(0.93)))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Ink.stroke))
            .shadow(color: .black.opacity(0.15), radius: 7, y: 3)
    }
}
extension View {
    func floating() -> some View { modifier(SurfacePanel()) }
    func insetWell() -> some View {
        self.background(RoundedRectangle(cornerRadius: 6).fill(Ink.well))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Ink.stroke))
    }
}

struct ScalarField: View {
    var title: String
    var value: Double
    var suffix = "mm"
    var onCommit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    @State private var invalid = false
    private func refresh() {
        text = value.display(7)
        invalid = false
    }
    private func commit() {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let n = Double(cleaned), n.isFinite else {
            invalid = true
            return
        }
        invalid = false
        if n != value && cleaned != value.display(7) { onCommit(n) }
        text = value.display(7)
    }
    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(Ink.hint).lineLimit(1).minimumScaleFactor(0.82)
            Spacer(minLength: 1)
            HStack(spacing: 5) {
                TextField("", text: $text)
                    .accessibilityLabel(title)
                    .textFieldStyle(.plain).focused($focused).multilineTextAlignment(.trailing)
                    .monospacedDigit().onSubmit {
                        commit()
                        if !invalid { focused = false }
                    }
                    .preference(key: InvalidNumber.self, value: invalid)
                    .onChange(of: text) { _, n in
                        if focused { invalid = Double(n.replacingOccurrences(of: ",", with: "."))?.isFinite != true }
                    }
                    .onChange(of: focused) { _, now in
                        if !now && text != value.display(7) {
                            commit()
                            if invalid { refresh() }
                        }
                    }
                    .onExitCommand {
                        refresh()
                        focused = false
                    }
                if !suffix.isEmpty { Text(suffix).font(.system(size: 10)).foregroundStyle(Ink.hint) }
            }
            .padding(.horizontal, 8).frame(width: 117, height: 27)
            .insetWell()
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(invalid ? Color.red : focused ? Ink.blue : Color.clear))
        }
        .onAppear { refresh() }
        .onChange(of: value) { _, _ in refresh() }
    }
}

struct Readout: View {
    var label: String
    var value: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(label).foregroundStyle(Ink.hint)
            Spacer(minLength: 2)
            Text(value).monospacedDigit().multilineTextAlignment(.trailing).lineLimit(2).textSelection(.enabled)
        }
    }
}
struct DragBar: NSViewRepresentable {
    final class Handle: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: event) }
        }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ nsView: Handle, context: Context) {}
}

struct MessageBar: View {
    @ObservedObject var studio: Studio
    var body: some View {
        if let error = studio.problem {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Ink.amber)
                Text(error).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Spacer(minLength: 1)
                Button {
                    studio.problem = nil
                } label: {
                    Image(systemName: "xmark")
                }.buttonStyle(.plain)
            }.font(.system(size: 12)).padding(12).frame(maxWidth: 480).floating()
        }
    }
}
