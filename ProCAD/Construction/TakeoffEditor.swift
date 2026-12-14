import SwiftUI
import UniformTypeIdentifiers

struct TakeoffEditor: View {
    @ObservedObject var studio: Studio
    @State var site: Building
    @State private var level: PartID?
    @State private var visibleOnly = true
    @State private var category: Category?
    @State private var price = 0.0
    @State private var waste = 0.0

    private var ledger: Ledger? {
        guard let scene = studio.scene else { return nil }
        var proposal = studio.project
        proposal.building = site
        return Ledger(project: proposal, scene: scene, level: level, visibleOnly: visibleOnly)
    }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "list.bullet.rectangle", title: "Quantity takeoff",
                subtitle:
                    "Net modeled quantities by component. Enter your own USD rates and allowances for a priced subtotal."
            )
            if let ledger {
                VStack(alignment: .leading, spacing: 13) {
                    HStack {
                        Picker("Level", selection: $level) {
                            Text("All levels").tag(PartID?.none)
                            ForEach(site.levels) { l in Text(l.name).tag(Optional(l.id)) }
                        }.frame(width: 218)
                        Toggle("Visible only", isOn: $visibleOnly)
                        Spacer()
                        Picker("Units", selection: $site.units) {
                            ForEach(DrawingUnits.allCases, id: \.self) { unit in Text(unit.rawValue).tag(unit) }
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 198)
                        Button("Export CSV…") { save(ledger) }.disabled(ledger.lines.isEmpty)
                    }
                    if ledger.lines.isEmpty {
                        Text(
                            "No construction components in this scope. Import a plan or place a wall, slab or framing member."
                        )
                        .foregroundStyle(Ink.hint).frame(maxWidth: .infinity, minHeight: 230)
                    } else {
                        Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 8) {
                            GridRow {
                                Text("Component").gridColumnAlignment(.leading)
                                Text("Count")
                                Text("Net quantity")
                                Text("Extra")
                                Text("Order quantity")
                                Text("Rate")
                                Text("Amount")
                                Color.clear.frame(width: 30, height: 1)
                            }.font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.hint)
                            Separator().gridCellUnsizedAxes(.horizontal)
                            ForEach(ledger.lines) { line in
                                let unit = line.category.basis.symbol(site.units)
                                GridRow {
                                    Text(line.category.rawValue).frame(width: 98, alignment: .leading)
                                    Text("\(line.count)").frame(width: 40, alignment: .trailing)
                                    Text(line.quantity.display(3) + " " + unit).frame(width: 124, alignment: .trailing)
                                    Text((line.rate?.wastePercent ?? 0).display(1) + "%").frame(
                                        width: 52, alignment: .trailing)
                                    Text(line.orderQuantity.display(3) + " " + unit).frame(
                                        width: 118, alignment: .trailing)
                                    Text(line.rate.map { "$" + $0.unitPrice.display(4) } ?? "—").frame(
                                        width: 95, alignment: .trailing)
                                    Text(line.cost.map(currency) ?? "Unpriced").foregroundStyle(
                                        line.cost == nil ? Ink.hint : Ink.text
                                    )
                                    .frame(width: 122, alignment: .trailing)
                                    Glyph(icon: "pencil", tip: "Edit rate", active: category == line.category, size: 25)
                                    {
                                        price = line.rate?.unitPrice ?? 0
                                        waste = line.rate?.wastePercent ?? 0
                                        category = line.category
                                    }
                                }
                            }
                        }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
                        if let category {
                            HStack(spacing: 12) {
                                Text(category.rawValue).fontWeight(.semibold)
                                ScalarField(
                                    title: "USD / " + category.basis.symbol(site.units), value: price, suffix: ""
                                ) { price = $0 }.frame(width: 187)
                                ScalarField(title: "Extra", value: waste, suffix: "%") { waste = $0 }.frame(width: 167)
                                Spacer()
                                Button("Clear rate") {
                                    site.rates.removeAll { $0.category == category }
                                    self.category = nil
                                }
                                Button("Set rate") {
                                    site.rates.removeAll { $0.category == category }
                                    site.rates.append(
                                        Rate(
                                            category: category, units: site.units, unitPrice: price, wastePercent: waste
                                        ))
                                    self.category = nil
                                }.disabled(price < 0 || price > 1e9 || !(0...100).contains(waste))
                            }.padding(10).insetWell()
                        }
                        Separator()
                        HStack {
                            let doors = ledger.lines.reduce(0) { $0 + $1.doorCount }
                            let windows = ledger.lines.reduce(0) { $0 + $1.windowCount }
                            Text("\(doors) door openings · \(windows) window openings")
                            Spacer()
                            if ledger.missing > 0 {
                                Text("\(ledger.missing) unpriced categories").foregroundStyle(Ink.amber)
                            }
                            Text("Priced subtotal").foregroundStyle(Ink.hint)
                            Text(currency(ledger.subtotal)).font(.system(size: 18, weight: .semibold)).monospacedDigit()
                        }
                        let excluded = studio.project.features.filter {
                            $0.component == nil && ($0.visible || !visibleOnly)
                        }.count
                        if excluded > 0 {
                            Text(
                                "\(excluded) unclassified solids omitted, including any Boolean results. Hidden source parts are excluded in visible-only mode."
                            ).font(.system(size: 11)).foregroundStyle(Ink.amber)
                        }
                        Text(
                            "Wall quantities use one net face. Panel stock uses one broad face. Concrete uses volume, framing uses length and columns use count. Joins may overlap. Verify quantities before bidding."
                        )
                        .font(.system(size: 12)).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(18)
            }
            EditorActions(studio: studio, primary: "Save rates & units", enabled: category == nil) {
                var next = studio.project
                next.building = site
                studio.restyle(next, label: "Takeoff rates", dismiss: true)
            }
        }.frame(width: 864)
            .onChange(of: site.units) { _, _ in category = nil }
            .onChange(of: level) { _, _ in category = nil }
            .onChange(of: visibleOnly) { _, _ in category = nil }
    }
    private func currency(_ n: Double) -> String {
        n.formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
    }
    private func save(_ value: Ledger) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = studio.title + " – Takeoff.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try value.csv().write(to: url, options: .atomic)
            studio.status = "Saved " + url.lastPathComponent
        } catch { studio.problem = error.localizedDescription }
    }
}
