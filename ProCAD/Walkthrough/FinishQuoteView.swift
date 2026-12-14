import SwiftUI
import UniformTypeIdentifiers

/// The compact comparison and the itemized breakdown use the same priced
/// quantities and the same rule for missing rate coverage.
struct CostBadge: View {
    var comparison: FinishComparison
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(comparison.legend).font(.system(size: 10, weight: .medium)).foregroundStyle(
                        comparison.exampleCount > 0 ? Ink.amber : Ink.hint)
                    HStack(spacing: 6) {
                        Text("B − A").foregroundStyle(Ink.hint).font(.system(size: 11))
                        Text(comparison.deltaText).font(.system(size: 16, weight: .semibold)).monospacedDigit()
                            .foregroundStyle((comparison.delta ?? 0) < 0 ? Ink.green : Ink.text)
                        if comparison.partial { Image(systemName: "exclamationmark.circle").foregroundStyle(Ink.amber) }
                    }
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Ink.hint)
            }.padding(.horizontal, 11).frame(minHeight: 53).insetWell()
        }.buttonStyle(.plain).help("Compare costs and edit supplier rates")
    }
}

struct FinishQuoteView: View {
    let a: Project
    let b: Project
    let scene: KernelScene
    let labels: (String, String)
    let apply: (FinishPricing) -> Void
    @State private var book: FinishPricing
    @State private var editing: FinishKey?
    @State private var price = ""
    @State private var allowance = ""
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    init(a: Project, b: Project, scene: KernelScene, labels: (String, String), apply: @escaping (FinishPricing) -> Void)
    {
        self.a = a
        self.b = b
        self.scene = scene
        self.labels = labels
        self.apply = apply
        _book = State(initialValue: b.finishBook)
    }
    private var result: FinishComparison {
        var value = b
        value.finishBook = book
        return FinishComparison(a: a, b: value, scene: scene)
    }
    private func metric(_ label: String, _ value: String, _ color: Color = Ink.text) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.hint).lineLimit(1)
            Text(value).font(.system(size: 20, weight: .semibold)).monospacedDigit().foregroundStyle(color)
                .lineLimit(1).minimumScaleFactor(0.65)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(12).insetWell()
    }
    var body: some View {
        let quote = result
        VStack(spacing: 0) {
            EditorHeader(
                icon: "dollarsign.circle", title: "Finish cost comparison",
                subtitle:
                    "Visible finish quantities across the model · USD · materials only. Labor and tax are excluded.")
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    metric(
                        "A   " + labels.0 + (quote.missingA > 0 ? " · partial" : ""),
                        FinishComparison.money(quote.subtotalA))
                    metric(
                        "B   " + labels.1 + (quote.missingB > 0 ? " · partial" : ""),
                        FinishComparison.money(quote.subtotalB))
                    metric("Difference   B − A", quote.deltaText, (quote.delta ?? 0) < 0 ? Ink.green : Ink.text)
                }
                HStack {
                    Toggle("Include example rates", isOn: $book.examples).disabled(editing != nil)
                    Spacer()
                    Text(quote.legend).font(.system(size: 12, weight: .medium))
                        .foregroundStyle(quote.exampleCount > 0 ? Ink.amber : Ink.hint)
                }
                HStack(spacing: 8) {
                    Text("Surface & finish").frame(width: 166, alignment: .leading)
                    Text("Qty A / B").frame(width: 117, alignment: .trailing)
                    Text("Unit rate").frame(width: 100, alignment: .trailing)
                    Text("Extra").frame(width: 47, alignment: .trailing)
                    Text("A").frame(width: 94, alignment: .trailing)
                    Text("B").frame(width: 94, alignment: .trailing)
                    Text("Change").frame(width: 106, alignment: .trailing)
                    Spacer()
                }.font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.hint)
                Separator()
                if quote.lines.isEmpty {
                    Text("No visible architectural finish quantities. Add walls, flooring or cabinetry.")
                        .foregroundStyle(Ink.hint).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(quote.lines) { line in
                                row(line)
                                Separator()
                            }
                        }
                    }
                }
                if let key = editing, let line = quote.lines.first(where: { $0.key == key }) { editRate(line) }
                if let problem { Text(problem).foregroundStyle(Ink.amber).font(.callout) }
                if quote.partial {
                    Text(
                        quote.missingChanges > 0
                            ? "Enter prices for \(quote.missingChanges) changed finish lines to calculate a difference. Unpriced work is excluded from each subtotal."
                            : "Unpriced, unchanged quantities are omitted from both subtotals. They cancel in the difference."
                    )
                    .foregroundStyle(Ink.amber).font(.system(size: 12))
                }
                Text(notes(quote)).font(.system(size: 11)).foregroundStyle(Ink.hint).fixedSize(
                    horizontal: false, vertical: true)
            }.padding(.horizontal, 18).padding(.vertical, 12)
            Separator()
            HStack {
                Button("Export comparison CSV…") { export(quote) }.disabled(quote.lines.isEmpty || editing != nil)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save rates") {
                    apply(book)
                    dismiss()
                }.keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).tint(Ink.active).disabled(editing != nil)
            }.padding(15)
        }.frame(width: 882, height: 623).foregroundStyle(Ink.text).font(.system(size: 12)).background(Ink.panel)
            .preferredColorScheme(.dark)
    }
    private func notes(_ q: FinishComparison) -> String {
        var message =
            "Examples are fictional. Enter actual prices with the pencil. Unit rates apply to both options. Walls use one net face, panels one broad face, trim length and hardware piece count."
        if q.usesSlab { message += " Flooring includes full slab footprints where no separate flooring is shown." }
        if q.skippedSlab { message += " Levels with visible flooring exclude slab tops." }
        if q.omitted > 0 { message += " \(q.omitted) non-finish bodies excluded." }
        return message
    }
    private func row(_ line: FinishCost) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                FinishSample(finish: line.finish).frame(width: 25, height: 25).clipShape(
                    RoundedRectangle(cornerRadius: 5))
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.key.name).fontWeight(.medium)
                    Text(line.key.category.rawValue).font(.system(size: 10)).foregroundStyle(Ink.hint)
                }
            }.frame(width: 166, alignment: .leading)
            Text("\(line.quantityA.display(3)) / \(line.quantityB.display(3)) \(line.symbol)").frame(
                width: 117, alignment: .trailing)
            VStack(alignment: .trailing, spacing: 2) {
                Text(line.displayedRate.map { "$" + $0.display(4) } ?? "—")
                Text(line.source.rawValue).font(.system(size: 10))
                    .foregroundStyle(line.source == .entered ? Ink.green : Ink.amber)
            }.frame(width: 100, alignment: .trailing)
            Text(line.waste.display(1) + "%").frame(width: 47, alignment: .trailing)
            Text(FinishComparison.money(line.amountA)).frame(width: 94, alignment: .trailing)
            Text(FinishComparison.money(line.amountB)).frame(width: 94, alignment: .trailing)
            Text(FinishComparison.money(line.change, signed: true)).frame(width: 106, alignment: .trailing)
                .foregroundStyle(line.changed ? Ink.text : Ink.hint)
            Glyph(icon: "pencil", tip: "Price \(line.key.name)", active: editing == line.key, size: 25) {
                editing = line.key
                price = line.displayedRate?.display(6) ?? ""
                allowance = line.waste.display(3)
                problem = nil
            }.disabled(editing != nil && editing != line.key)
            Spacer(minLength: 0)
        }.lineLimit(1).minimumScaleFactor(0.68).monospacedDigit().frame(height: 42)
    }
    private func editRate(_ line: FinishCost) -> some View {
        HStack(spacing: 8) {
            Text(line.key.name).fontWeight(.semibold).lineLimit(1).frame(maxWidth: 120, alignment: .leading)
            Text("USD / " + line.symbol).foregroundStyle(Ink.hint)
            TextField("Price", text: $price).frame(width: 92).accessibilityLabel("Unit price in dollars")
            Text("Extra %").foregroundStyle(Ink.hint)
            TextField("0", text: $allowance).frame(width: 52)
            if let base = b.building?.rates.first(where: { $0.category == line.key.category }) {
                Button("Copy takeoff") {
                    let basis = line.key.category.basis
                    price = (base.unitPrice * basis.factor(b.units) / basis.factor(base.units)).display(6)
                    allowance = base.wastePercent.display(3)
                }.help("Copy the takeoff category rate to this finish")
            }
            Spacer(minLength: 4)
            if line.source == .entered {
                Button("Clear") {
                    book.rates.removeAll { $0.key == line.key }
                    editing = nil
                    problem = nil
                }
            }
            Button("Cancel") {
                editing = nil
                problem = nil
            }
            Button("Set price") {
                guard let n = Double(price.trimmingCharacters(in: .whitespaces)),
                    let margin = Double(allowance.trimmingCharacters(in: .whitespaces))
                else {
                    problem = "Enter a numeric price and allowance."
                    return
                }
                do {
                    try book.set(FinishRate(key: line.key, units: b.units, price: n, allowance: margin))
                    editing = nil
                    problem = nil
                } catch { problem = error.localizedDescription }
            }.buttonStyle(.borderedProminent).tint(Ink.active)
        }.textFieldStyle(.roundedBorder).padding(9).insetWell()
    }
    private func export(_ value: FinishComparison) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = b.name + " – Finish comparison.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try value.csv(labels: labels).write(to: url, options: .atomic) } catch {
            problem = error.localizedDescription
        }
    }
}
