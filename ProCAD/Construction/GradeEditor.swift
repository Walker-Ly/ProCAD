import SwiftUI
import UniformTypeIdentifiers
import simd

struct GradeEditor: View {
    @ObservedObject var studio: Studio
    @State private var terrain: Feature
    @State private var level: Level
    @State private var grid: GradeGrid
    @State private var study: GradeStudy?
    @State private var evaluated: Feature?
    @State private var station = 0
    @State private var xSlope = 1.5
    @State private var ySlope = 2.0
    @State private var startZ = 0.0
    @State private var problem: String?
    @State private var controls = 0
    @State private var changeMap = false
    @State private var alignPlants = false

    init(studio: Studio, feature: Feature?) {
        self.studio = studio
        let levels = studio.project.building?.levels ?? Building().levels
        let datum = levels.first { $0.id == (feature?.levelID ?? studio.selected?.levelID) } ?? levels[0]
        _level = State(initialValue: datum)
        var surface = feature ?? Feature.part(.terrain, level: datum)
        if feature == nil && studio.project.visibleCount > 0 {
            let box = studio.bounds
            surface.origin = Point3(box.center.x, box.center.y, datum.elevation)
            surface.size = Point3(max(6000, box.span.x + 4500), max(4500, box.span.y + 4500), 1000)
        }
        _terrain = State(initialValue: surface)
        _grid = State(initialValue: surface.grade ?? GradeGrid())
        _startZ = State(initialValue: surface.origin.z)
    }
    private var value: Feature {
        var f = terrain
        f.grade = grid
        return f
    }
    private var units: DrawingUnits { studio.project.units }
    private var selected: Int { min(station, grid.elevations.count - 1) }
    private var ready: Bool { study != nil && evaluated == value }
    private var indexName: String { "R\(selected/grid.columns+1) · C\(selected%grid.columns+1)" }
    var body: some View {
        let input = value
        VStack(spacing: 0) {
            EditorHeader(
                icon: "mountain.2", title: "Contour · Site grading",
                subtitle:
                    "Edit a rectangular survey in millimeters or your display units. Spot heights are absolute Z. Select stations directly in the plan."
            )
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Picker("Surface", selection: $grid.proposed) {
                            Text("Existing").tag(false)
                            Text("Proposed").tag(true)
                        }
                        .pickerStyle(.segmented).frame(width: 235)
                        Spacer()
                        Toggle("Cut / fill colors", isOn: $changeMap).controlSize(.small)
                        Button("Import CSV…", action: load)
                    }.padding(12)
                    GradeMap(
                        feature: input, grid: grid, lines: ready ? study?.contours ?? [] : [], selected: selected,
                        changes: changeMap
                    ) {
                        station = $0
                        controls = 0
                    }.background(Ink.canvas)
                    HStack {
                        if changeMap {
                            Label("Cut", systemImage: "circle.fill").foregroundStyle(Ink.amber)
                            Label("Fill", systemImage: "circle.fill").foregroundStyle(Ink.blue)
                        } else {
                            Text("Lower").foregroundStyle(Ink.blue)
                            LinearGradient(
                                colors: [Ink.blue, Ink.green, Ink.amber], startPoint: .leading, endPoint: .trailing
                            )
                            .frame(width: 114, height: 7).clipShape(Capsule())
                            Text("Higher").foregroundStyle(Ink.amber)
                        }
                        Spacer()
                        if ready {
                            Text("\(grid.elevations.count) stations  ·  " + units.length(grid.interval) + " contours")
                        } else if problem == nil {
                            ProgressView().controlSize(.small)
                        }
                    }.font(.system(size: 11)).foregroundStyle(Ink.hint).padding(12)
                    Separator()
                    HStack(spacing: 12) {
                        amount("Cut", ready ? study?.cut : nil, Ink.amber)
                        amount("Fill", ready ? study?.fill : nil, Ink.blue)
                        let net = study?.net ?? 0
                        amount(
                            net > 0 ? "Net fill" : (net < 0 ? "Net cut" : "Balance"), ready ? abs(net) : nil, Ink.text)
                        Spacer()
                        Menu("Export") {
                            Button("Station CSV…") { save(false) }
                            Button("Earthwork report…") { save(true) }
                        }.fixedSize().disabled(!ready)
                    }.padding(13)
                }
                Separator(vertical: true)
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Controls", selection: $controls) {
                        Text("Spots").tag(0)
                        Text("Grid").tag(1)
                        Text("Report").tag(2)
                    }.labelsHidden().pickerStyle(.segmented)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 11) {
                            if controls == 0 { spot } else if controls == 1 { layout } else { report }
                        }.padding(.vertical, 2).padding(.trailing, 3)
                    }
                }.frame(width: 278).padding(15)
            }.frame(height: 448).disabled(studio.busy)
            if let problem { Text(problem).foregroundStyle(Ink.amber).lineLimit(2).padding(.horizontal, 14) }
            EditorActions(
                studio: studio, primary: studio.project[input.id] == nil ? "Add terrain" : "Update terrain",
                enabled: ready
            ) {
                if alignPlants {
                    var p = studio.project
                    if p.building == nil { p.building = Building(levels: [level]) }
                    p.put(input)
                    let n = p.placeOnGrade(input)
                    studio.apply(
                        p, label: "Grade site and place \(n) plants", selecting: input.id, fit: true, dismiss: true)
                } else {
                    studio.putComponents([input], level: level)
                }
            }
        }.frame(width: 956)
            .task(id: input) { await compute(input) }
    }
    private func amount(_ title: String, _ number: Double?, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionTag(title)
            Text(number.map { ($0 / Basis.volume.factor(units)).display(2) + " " + Basis.volume.symbol(units) } ?? "—")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(tint).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func height(_ i: Int) -> Binding<Double> {
        Binding(
            get: { grid.elevations[selected][i] + terrain.origin.z },
            set: { v in
                if v.isFinite { grid.elevations[selected][i] = v - terrain.origin.z }
            })
    }
    private var spot: some View {
        let p = grid.point(selected, in: terrain)
        return Group {
            SectionTag("Station " + indexName)
            Readout(label: "East", value: units.length(p.x))
            Readout(label: "North", value: units.length(p.y))
            LengthField("Existing Z", height(0), units).id("existing-" + indexName)
            LengthField("Proposed Z", height(1), units).id("proposed-" + indexName)
            Readout(label: "Change", value: units.length(grid.elevations[selected].y - grid.elevations[selected].x))
            Separator()
            SectionTag("Plane on " + (grid.proposed ? "proposal" : "survey"))
            LengthField("Southwest Z", $startZ, units)
            ScalarField(title: "Slope X", value: xSlope, suffix: "%") { xSlope = $0 }
            ScalarField(title: "Slope Y", value: ySlope, suffix: "%") { ySlope = $0 }
            Button("Apply plane to selected surface") {
                grid.applyPlane(base: startZ - terrain.origin.z, xPercent: xSlope, yPercent: ySlope, size: terrain.size)
            }
            Button("Reset proposal to survey") {
                for i in grid.elevations.indices { grid.elevations[i].y = grid.elevations[i].x }
            }
            Text(
                "Applying a plane replaces every spot on this surface in the draft. Cancel leaves the model unchanged."
            ).font(.callout).foregroundStyle(Ink.hint)
        }
    }
    private func change(_ horizontal: Bool) -> Binding<Int> {
        Binding(
            get: { horizontal ? grid.columns : grid.rows },
            set: { n in
                do {
                    grid = try grid.resampled(columns: horizontal ? n : grid.columns, rows: horizontal ? grid.rows : n)
                    station = 0
                } catch { problem = error.localizedDescription }
            })
    }
    private var layout: some View {
        Group {
            TextField("Site name", text: $terrain.name)
            Picker(
                "Level",
                selection: Binding(
                    get: { level.id },
                    set: { id in
                        if let l = studio.project.building?.levels.first(where: { $0.id == id }) {
                            let dz = l.elevation - level.elevation
                            level = l
                            terrain.origin.z += dz
                            startZ += dz
                            terrain.component?.level = id
                        }
                    })
            ) { ForEach(studio.project.building?.levels ?? [level]) { l in Text(l.name).tag(l.id) } }
            Stepper("\(grid.columns) columns", value: change(true), in: 2...41)
            Stepper("\(grid.rows) rows", value: change(false), in: 2...41)
            Text("Changing the grid interpolates both sets of heights. Keep the original survey for reference.").font(
                .callout
            ).foregroundStyle(Ink.hint)
            LengthField("Width X", $terrain.size.x, units)
            LengthField("Depth Y", $terrain.size.y, units)
            LengthField("Center X", $terrain.origin.x, units)
            LengthField("Center Y", $terrain.origin.y, units)
            LengthField("Base depth", $terrain.size.z, units)
            LengthField("Contour step", $grid.interval, units)
            Toggle("Set plant bases to this grade", isOn: $alignPlants)
            Text("Applies to all tree and shrub centers on this level inside the survey.").font(.callout)
                .foregroundStyle(Ink.hint)
            SectionTag("Station file")
            Text(
                "Use a complete, uniformly spaced XY grid with one numeric row per station. The header is shown below."
            )
            .font(.callout).foregroundStyle(Ink.hint)
            Text("x_mm,y_mm,existing_mm,proposed_mm").font(.system(size: 10, design: .monospaced)).textSelection(
                .enabled)
        }
    }
    @ViewBuilder private var report: some View {
        if let s = study, ready {
            SectionTag("Selected surface")
            Readout(label: "Min Z", value: units.length(s.low))
            Readout(label: "Max Z", value: units.length(s.high))
            Readout(label: "Steepest grade", value: (s.maximumGrade * 100).display(2) + "%")
            Readout(
                label: "Plan area",
                value: (s.footprint / Basis.area.factor(units)).display(2) + " " + Basis.area.symbol(units))
            Readout(
                label: "Surface area",
                value: (s.area / Basis.area.factor(units)).display(2) + " " + Basis.area.symbol(units))
            LengthField("Contour step", $grid.interval, units)
            Separator()
            SectionTag("Quantities")
            Text(
                "Each cell uses the southwest to northeast diagonal. Cut and fill integrate the height difference separately on each side of the zero line."
            )
            Text(
                "Earthwork excludes bulking, compaction, stripping and construction allowances. The base below the lowest spot is excluded from the difference."
            )
            Text("Confirm site coordinates and field measurements before use.").foregroundStyle(Ink.amber)
        }
    }
    private func compute(_ input: Feature) async {
        let token = CancelToken()
        let base = level
        study = nil
        evaluated = nil
        problem = nil
        do {
            try await Task.sleep(for: .milliseconds(125))
            let worker = Task.detached(priority: .userInitiated) {
                var sample = input
                sample.group = nil
                let project = Project(features: [sample], building: Building(levels: [base]))
                let scene = try KernelScene.evaluate(project, token: token)
                return try GradeStudy(scene, terrain: sample, token: token)
            }
            let result = try await withTaskCancellationHandler(
                operation: { try await worker.value },
                onCancel: {
                    worker.cancel()
                    token.cancel()
                })
            try Task.checkCancellation()
            if input == value {
                study = result
                evaluated = input
            }
        } catch is CancellationError { return } catch { if !Task.isCancelled { problem = error.localizedDescription } }
    }
    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var f = try GradeGrid.read(Folio.read(url, limit: 2 * 1024 * 1024), level: level)
            f.name = terrain.name
            f.id = terrain.id
            f.group = terrain.group
            f.finish = terrain.finish
            station = 0
            grid = f.grade!
            terrain = f
            startZ = grid.height(0) + level.elevation
            controls = 0
            problem = nil
        } catch { studio.problem = error.localizedDescription }
    }
    private func save(_ report: Bool) {
        guard let study else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = terrain.name + (report ? " – earthwork.csv" : " – spots.csv")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try (report ? study.report(units) : grid.csv(value)).write(to: url, options: .atomic) } catch {
            studio.problem = error.localizedDescription
        }
    }
}

private struct GradeMap: View {
    var feature: Feature
    var grid: GradeGrid
    var lines: [GradeStudy.Line]
    var selected: Int
    var changes: Bool
    let pick: (Int) -> Void
    var body: some View {
        GeometryReader { geo in
            let points = grid.elevations.indices.map { grid.point($0, in: feature) }
            let t = PlanTransform(points: points, size: geo.size, inset: 26)
            Canvas { ctx, _ in
                let values = grid.elevations.indices.map {
                    changes ? grid.elevations[$0].y - grid.elevations[$0].x : grid.height($0)
                }
                let minZ = values.min() ?? 0
                let maxZ = values.max() ?? 0
                func fill(_ v: Double) -> Color {
                    if changes {
                        let q = abs(v) / max(1, abs(minZ), abs(maxZ))
                        return (v < 0 ? Ink.amber : Ink.blue).opacity(0.12 + 0.69 * q)
                    }
                    let a = (v - minZ) / max(1, maxZ - minZ)
                    return Color(red: 0.10 + 0.68 * a, green: 0.32 + 0.37 * a, blue: 0.56 - 0.35 * a)
                }
                func triangle(_ a: Int, _ b: Int, _ c: Int) {
                    var shape = Path()
                    shape.addLines([a, b, c].map { t.screen(points[$0]) })
                    shape.closeSubpath()
                    ctx.fill(shape, with: .color(fill((values[a] + values[b] + values[c]) / 3)))
                    ctx.stroke(shape, with: .color(.white.opacity(0.18)), lineWidth: 0.5)
                }
                for j in 0..<(grid.rows - 1) {
                    for i in 0..<(grid.columns - 1) {
                        let k = j * grid.columns + i
                        triangle(k, k + 1, k + grid.columns + 1)
                        triangle(k, k + grid.columns + 1, k + grid.columns)
                    }
                }
                var path = Path()
                for l in lines {
                    path.move(to: t.screen(l.a))
                    path.addLine(to: t.screen(l.b))
                }
                ctx.stroke(path, with: .color(.white.opacity(0.74)), lineWidth: 1.03)
                let dense = grid.columns > 9 || grid.rows > 7
                for i in points.indices {
                    let p = t.screen(points[i])
                    let size: Double = i == selected ? 12 : (dense ? 3 : 6)
                    let circle = Path(
                        ellipseIn: CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size))
                    ctx.fill(circle, with: .color(i == selected ? Ink.amber : .white))
                    ctx.stroke(circle, with: .color(Ink.canvas), lineWidth: 1)
                    if !dense || i == selected {
                        let s = (values[i] + (changes ? 0 : feature.origin.z)).display(0)
                        ctx.draw(
                            Text(s).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(
                                .white),
                            at: CGPoint(x: p.x, y: p.y - 13), anchor: .center)
                    }
                }
            }.contentShape(Rectangle()).onTapGesture { location in
                let point = t.world(location)
                if let i = points.indices.min(by: {
                    simd_distance_squared(point, points[$0]) < simd_distance_squared(point, points[$1])
                }) {
                    pick(i)
                }
            }
        }
    }
}
