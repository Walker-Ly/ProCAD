import SwiftUI
import UniformTypeIdentifiers

struct TallyReview: View {
    @ObservedObject var studio: Studio
    private let pages: [DrawingPage]
    @State private var included: Set<String>
    @State private var exporting: Task<Void, Never>?

    init(studio: Studio) {
        self.studio = studio
        let p = studio.project
        let level = p.building?.levels.first(where: { $0.id == studio.drawingLevel }) ?? p.building?.levels.first
        let target = p.sheets.page(studio.drawingKind ?? p.defaultView, level: level)
        let choices = p.sheets.pages.filter { !$0.items.isEmpty }.sorted {
            $0.number.localizedStandardCompare($1.number) == .orderedAscending
        }
        pages = choices
        _included = State(initialValue: choices.contains(where: { $0.id == target.id }) ? [target.id] : [])
    }
    private var selected: [DrawingPage] { pages.filter { included.contains($0.id) } }
    private var units: DrawingUnits { studio.project.units }

    var body: some View {
        let priced = selected.compactMap(\.pricedSubtotal)
        let missing = selected.reduce(0) { $0 + $1.unpriced }
        VStack(spacing: 0) {
            EditorHeader(
                icon: "list.number", title: "2D takeoff",
                subtitle:
                    "Review the sheets to include. Rates apply to your marked quantities, including any extra material."
            )
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        SectionTag("Sheets")
                        Spacer()
                        Button("All") { included = Set(pages.map(\.id)) }
                        Button("None") { included = [] }
                    }.controlSize(.small)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 13) {
                            ForEach(pages) { page in
                                Toggle(
                                    isOn: Binding(
                                        get: { included.contains(page.id) },
                                        set: { on in
                                            if on { included.insert(page.id) } else { included.remove(page.id) }
                                        })
                                ) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(page.number + "  ·  " + page.kind.rawValue).lineLimit(1)
                                        let level = studio.project.building?.levels.first(where: {
                                            $0.id == page.levelID
                                        })?.name
                                        Text(
                                            (level.map { $0 + "  /  " } ?? "")
                                                + (page.showsTally ? "Visible" : "Hidden layer")
                                        )
                                        .font(.caption).foregroundStyle(page.showsTally ? Ink.hint : Ink.amber)
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.padding(15).frame(width: 245)
                Separator(vertical: true)
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        SectionTag("Item")
                        Spacer()
                        SectionTag("Net").frame(width: 94, alignment: .trailing)
                        SectionTag("Extra").frame(width: 55, alignment: .trailing)
                        SectionTag("USD").frame(width: 114, alignment: .trailing)
                    }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 9) {
                            ForEach(selected) { page in
                                Text(page.number + "   /   " + page.kind.rawValue).fontWeight(.semibold)
                                    .foregroundStyle(Ink.blue).padding(.top, 7)
                                ForEach(Array(page.items.enumerated()), id: \.element.id) { i, item in
                                    HStack {
                                        Text("\(i+1)   " + item.name).lineLimit(1)
                                        Spacer()
                                        Text(item.formatted(units)).frame(width: 94, alignment: .trailing)
                                        Text(item.allowance.display(2) + "%").frame(width: 55, alignment: .trailing)
                                        Text(FinishComparison.money(item.amount)).foregroundStyle(
                                            item.rate == nil ? Ink.amber : Ink.text
                                        )
                                        .frame(width: 114, alignment: .trailing)
                                    }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                                }
                            }
                        }
                    }
                    Separator()
                    HStack {
                        Text("Priced materials").fontWeight(.semibold)
                        if missing > 0 { Text("\(missing) unpriced").foregroundStyle(Ink.amber) }
                        Spacer()
                        Text(FinishComparison.money(priced.isEmpty ? nil : priced.reduce(0, +))).font(.headline)
                            .monospacedDigit()
                    }
                    Text(
                        "Each checked sheet includes all its traces, even on a hidden layer. Overlaps and repeated areas count twice. Model quantities, labor and tax are excluded."
                    )
                    .font(.callout).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
                }.padding(15)
            }.frame(height: 365).disabled(exporting != nil)
            Separator()
            HStack {
                Text("\(included.count) of \(pages.count) sheets").foregroundStyle(Ink.hint)
                Spacer()
                if let exporting {
                    ProgressView().controlSize(.small)
                    Button("Stop") { exporting.cancel() }
                } else {
                    Button("Close") { studio.editor = nil }.keyboardShortcut(.cancelAction)
                    Button("Save CSV…", action: save).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                        .tint(Ink.active).disabled(included.isEmpty)
                }
            }.controlSize(.large).padding(16)
        }.frame(width: 842)
            .onDisappear { exporting?.cancel() }
    }

    private func save() {
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.commaSeparatedText]
        picker.nameFieldStringValue = studio.title + " – 2D takeoff.csv"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        let selection = selected
        let units = units
        exporting = Task { @MainActor in
            defer { exporting = nil }
            let job = Task.detached(priority: .userInitiated) {
                let data = try TallyReport.csv(selection, units: units)
                try Task.checkCancellation()
                try data.write(to: url, options: .atomic)
            }
            do {
                try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                studio.status = "Saved " + url.lastPathComponent
                studio.editor = nil
            } catch is CancellationError { studio.status = "Takeoff export canceled" } catch {
                studio.problem = error.localizedDescription
            }
        }
    }
}
