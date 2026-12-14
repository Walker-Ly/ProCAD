import SwiftUI
import simd

private struct SymbolPicker: View {
    @Binding var value: TallySymbol
    var body: some View {
        Picker("Symbol", selection: $value) {
            ForEach(TallySymbol.allCases) { symbol in Text(symbol.rawValue).tag(symbol) }
        }
    }
}

struct TallyControls: View {
    @ObservedObject var draft: DraftingSession
    let kind: TallyKind
    let units: DrawingUnits
    var body: some View {
        TextField("Item name", text: $draft.itemName).textFieldStyle(.roundedBorder)
        if kind == .count { SymbolPicker(value: $draft.itemSymbol) }
        Text(
            kind == .count
                ? "Click each item once, then press Return."
                : (kind == .region
                    ? "Click corners of one closed area. Press Return to close."
                    : "Click the route in order. Press Return at the last point.")
        )
        .font(.callout).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
        if kind == .run && draft.pending.count > 1 {
            let pts = draft.pending.map(\.position)
            let total = zip(pts, pts.dropFirst()).reduce(0.0) { $0 + simd_distance($1.0, $1.1) }
            Readout(label: "Run so far", value: units.length(total))
        }
        HStack {
            Text("\(draft.pending.count) points").monospacedDigit()
            Spacer()
            Button("Back") { if !draft.pending.isEmpty { draft.pending.removeLast() } }.disabled(draft.pending.isEmpty)
            Button("Finish", action: draft.finishMeasurement).buttonStyle(.borderedProminent).tint(Ink.active)
                .disabled(draft.pending.count < kind.minimum)
        }
        Text("2D only. Points stay where you mark them when the model changes.").foregroundStyle(Ink.hint)
            .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
    }
}

struct TallyEdit: View {
    @ObservedObject var draft: DraftingSession
    let item: TallyItem
    let units: DrawingUnits
    @State private var rate = ""
    private var basis: Basis { item.path.kind.basis }
    private var current: Int { min(max(0, draft.vertex), item.path.points.count - 1) }
    private func setPrice() {
        let trimmed = rate.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            draft.changeItem { $0.rate = nil }
        } else if let value = Double(trimmed.replacingOccurrences(of: ",", with: ".")), (0...1e9).contains(value) {
            draft.changeItem { line in
                line.rate = value
                line.quotedIn = units
            }
        } else {
            draft.studio.problem = "Enter a nonnegative USD rate up to one billion, without thousands separators."
            return
        }
        rate = ""
        draft.studio.problem = nil
    }
    var body: some View {
        HStack {
            SectionTag(item.path.kind.title)
            Spacer()
            Glyph(icon: "trash", tip: "Delete measurement", size: 24, action: draft.removeMark)
        }
        TextField(
            "Name",
            text: Binding(
                get: { item.name },
                set: { value in
                    if !value.trimmingCharacters(in: .whitespaces).isEmpty { draft.changeItem { $0.name = value } }
                })
        ).textFieldStyle(.roundedBorder)
        if item.path.kind == .count {
            SymbolPicker(value: Binding(get: { item.symbol }, set: { v in draft.changeItem { $0.symbol = v } }))
        }
        Readout(label: "Measured", value: item.formatted(units))
        if draft.kind.plan {
            let parts = item.existingParts(in: draft.project)
            if !parts.isEmpty {
                Button("View 3D assembly") { draft.studio.showMeasuredParts(parts) }
                Text("3D parts are independent. Later 2D edits do not move them.").font(.caption).foregroundStyle(
                    Ink.hint)
            } else if !item.targets.isEmpty {
                Button("Build in 3D…") { draft.studio.editor = .traceBuild(draft.page, item) }
                    .buttonStyle(.borderedProminent).tint(Ink.active)
            }
        }
        if item.path.kind == .region {
            Readout(label: "Perimeter", value: units.length(item.path.length))
        }
        if item.path.kind != .count {
            ScalarField(title: "Allowance", value: item.allowance, suffix: "%") { v in
                draft.changeItem { $0.allowance = v }
            }
            Readout(
                label: "With extra",
                value: (item.net(units) * (1 + item.allowance / 100)).display(3) + " " + basis.symbol(units))
        }
        if let price = item.unitPrice(units) {
            HStack {
                Text("$" + price.display(6) + " / " + basis.symbol(units)).monospacedDigit()
                Spacer()
                Button("Clear rate") {
                    draft.changeItem { $0.rate = nil }
                    rate = ""
                }
            }
        }
        HStack {
            TextField("USD / " + basis.symbol(units), text: $rate).textFieldStyle(.roundedBorder).onSubmit {
                if !rate.isEmpty { setPrice() }
            }
            Button("Set rate", action: setPrice).disabled(rate.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        Readout(label: "Material", value: FinishComparison.money(item.amount))
        HStack {
            Stepper(
                "Point \(current+1) of \(item.path.points.count)",
                value: Binding(get: { current }, set: { draft.vertex = $0 }), in: 0...(item.path.points.count - 1))
            Button(draft.moveVertex ? "Cancel" : "Move") {
                draft.vertex = current
                draft.moveVertex.toggle()
            }
            Glyph(icon: "minus.circle", tip: "Remove this point", size: 21) {
                draft.vertex = current
                draft.editPoints { points, i in points.remove(at: i) }
            }.disabled(item.path.points.count <= item.path.kind.minimum)
        }
        DisclosureGroup("Point coordinates") {
            ForEach(0..<2, id: \.self) { axis in
                LengthField(
                    axis == 0 ? "X" : "Y",
                    Binding(
                        get: { item.path.points[current][axis] },
                        set: { value in
                            draft.vertex = current
                            draft.editPoints { points, i in points[i][axis] = value }
                        }), units)
            }
        }
    }
}

struct TallySchedule: View {
    @ObservedObject var draft: DraftingSession
    let units: DrawingUnits
    @State private var open = true
    var body: some View {
        let page = draft.page
        DisclosureGroup("2D takeoff (\(page.items.count))", isExpanded: $open) {
            VStack(spacing: 7) {
                if !page.showsTally {
                    Button("Show on drawing") { draft.updatePage { $0.hidden.removeAll { $0 == .tally } } }
                }
                ForEach(Array(page.items.enumerated()), id: \.element.id) { i, value in
                    Button {
                        draft.selectItem(value)
                    } label: {
                        HStack(spacing: 5) {
                            Text(String(i + 1)).monospacedDigit().frame(width: 20, alignment: .leading)
                            Text(value.name).lineLimit(1)
                            Spacer(minLength: 2)
                            Text(value.formatted(units)).monospacedDigit().lineLimit(1).layoutPriority(1)
                        }.padding(5).contentShape(Rectangle())
                            .background(
                                draft.chosen == value.id ? Ink.active.opacity(0.38) : Ink.bar,
                                in: RoundedRectangle(cornerRadius: 4))
                    }.buttonStyle(.plain)
                }
                Readout(
                    label: page.unpriced == 0 ? "Materials" : "Priced only",
                    value: FinishComparison.money(page.pricedSubtotal))
                if page.unpriced > 0 {
                    Text("\(page.unpriced) unpriced").foregroundStyle(Ink.amber)
                }
                Text("Manual traces only. Overlaps count twice. Labor and tax excluded.")
                    .font(.system(size: 11)).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
                Button("Export takeoff CSV…") { draft.studio.editor = .tallyReport }
            }.padding(.top, 7)
        }
    }
}
