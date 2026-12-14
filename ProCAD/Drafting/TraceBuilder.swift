import SwiftUI
import simd

/// Turning a manual measurement into solids is an explicit, undoable edit.
/// An existing assembly can be revisited without adding overlapping copies.
extension Studio {
    func showMeasuredParts(_ parts: [Feature]) {
        guard let first = parts.first, project[first.id] != nil else { return }
        mode = first.component.map { WorkspaceMode.workspace(for: $0.category) } ?? .interiors
        selection = Selection(id: first.id)
        settings.camera.look(.iso)
        fit()
    }
    func buildTrace(_ item: TallyItem, on page: DrawingPage, level: Level, using options: TraceBuild) {
        guard !busy else { return }
        do {
            let proposal = try options.applying(item, on: page, level: level, in: project)
            let ids = proposal.features.dropFirst(project.features.count).map(\.id)
            afterDismiss = { model in
                if let id = ids.first, let part = model.project[id] { model.showMeasuredParts([part]) }
            }
            apply(proposal, label: "Build " + item.name, selecting: ids.first, fit: true, dismiss: true)
        } catch { problem = error.localizedDescription }
    }
}

struct TraceBuilder: View {
    @Environment(\.invalidNumber) private var invalid
    @ObservedObject var studio: Studio
    let page: DrawingPage
    let item: TallyItem
    let levels: [Level]
    @State var level: Level
    @State var options: TraceBuild

    init(studio: Studio, page: DrawingPage, item: TallyItem) {
        self.studio = studio
        self.page = page
        self.item = item
        let levels = studio.project.building?.levels ?? [Level(name: "Level 1", elevation: 0)]
        self.levels = levels
        let id = page.levelID ?? studio.drawingLevel
        _level = State(initialValue: levels.first { $0.id == id } ?? levels[0])
        _options = State(initialValue: TraceBuild(item.targets.first ?? .part(.flooring)))
    }
    private var units: DrawingUnits { studio.project.units }
    private var count: Int {
        switch item.path.kind {
        case .region: 1
        case .run: item.path.points.count - 1
        case .count: item.path.points.count
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "cube", title: "Build from 2D takeoff",
                subtitle: page.number + "   /   " + item.name + "   /   " + item.formatted(units))
            HStack(spacing: 22) {
                VStack(alignment: .leading, spacing: 12) {
                    SectionTag("Plan geometry")
                    preview.frame(width: 224, height: 165).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 8))
                    Readout(label: "New parts", value: String(count))
                    Readout(label: "Finish", value: options.target.finish.name)
                }
                Separator(vertical: true)
                VStack(alignment: .leading, spacing: 11) {
                    Picker("Component", selection: Binding(get: { options.target }, set: { options = TraceBuild($0) }))
                    {
                        ForEach(item.targets) { value in Text(value.title).tag(value) }
                    }
                    Picker(
                        "Level",
                        selection: Binding(
                            get: { level.id },
                            set: { id in
                                if let choice = levels.first(where: { $0.id == id }) { level = choice }
                            })
                    ) {
                        ForEach(levels) { l in Text(l.name).tag(l.id) }
                    }.disabled(page.levelID != nil || levels.count == 1)
                    if item.path.kind != .region {
                        let label =
                            options.target == .downlight ? "Diameter" : (item.path.kind == .run ? "Thickness" : "Width")
                        LengthField(label, $options.width, units)
                    }
                    LengthField(item.path.kind == .region ? "Thickness" : "Height", $options.height, units)
                    LengthField("Base offset", $options.base, units)
                    if options.target == .downlight {
                        ScalarField(title: "Light strength", value: options.intensity, suffix: "") {
                            options.intensity = $0
                        }
                    } else if item.path.kind == .count
                        && studio.project.features.contains(where: {
                            $0.grade != nil && $0.visible && $0.levelID == level.id
                        })
                    {
                        Toggle("Base follows grade", isOn: $options.followGrade)
                    }
                    Text(
                        options.followGrade
                            ? "Base offset is relative to the surface at each point."
                            : "Base offset is measured from the selected level. Negative values place the base below it."
                    )
                    .font(.callout).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
                }.frame(width: 287)
            }.fixedSize(horizontal: false, vertical: true).padding(20)
            if item.path.kind == .run {
                Text(
                    "One straight solid per segment, centered on the run. Ends are square. Review overlaps and gaps at corners."
                )
                .font(.callout).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 10)
            }
            Text(
                "This creates an editable assembly. Later changes do not sync with the trace. The 2D estimate stays separate from model pricing."
            )
            .foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.bottom, 18)
            Separator()
            HStack {
                if studio.busy {
                    ProgressView().controlSize(.small)
                    Text("Checking solids…")
                }
                Spacer()
                Button("Cancel") { studio.editor = nil }.keyboardShortcut(.cancelAction)
                Button("Build in 3D") { studio.buildTrace(item, on: page, level: level, using: options) }
                    .buttonStyle(.borderedProminent).tint(Ink.active).keyboardShortcut(.defaultAction)
                    .disabled(item.targets.isEmpty || invalid)
            }.controlSize(.large).padding(16)
        }.frame(width: 618).disabled(studio.busy)
    }
    private var preview: some View {
        Canvas { canvas, size in
            let points = item.path.points
            let lo = points.reduce(points[0], simd_min)
            let hi = points.reduce(points[0], simd_max)
            let span = hi - lo
            let k = min((size.width - 40) / max(1, span.x), (size.height - 40) / max(1, span.y))
            let center = (lo + hi) * 0.5
            let chart = points.map { p in
                CGPoint(x: size.width / 2 + (p.x - center.x) * k, y: size.height / 2 - (p.y - center.y) * k)
            }
            if item.path.kind != .count {
                var path = Path()
                path.addLines(chart)
                if item.path.kind == .region {
                    path.closeSubpath()
                    canvas.fill(path, with: .color(Ink.blue.opacity(0.20)))
                }
                canvas.stroke(path, with: .color(Ink.blue), lineWidth: 2.2)
            }
            for p in chart {
                canvas.fill(
                    Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(Ink.green))
            }
        }
    }
}
