import SwiftUI
import simd

enum SiteTool: String {
    case roof = "Fit roof"
    case skin = "Clad wall"
    case infill = "Doors & glass"
    case row = "Planting row"
    case fixture = "Furniture"
    case pergola = "Pergola"
    var icon: String {
        switch self {
        case .roof: "house"
        case .skin: "rectangle.split.3x1"
        case .infill: "door.left.hand.open"
        case .row: "tree"
        case .fixture: "sofa"
        case .pergola: "square.grid.3x3"
        }
    }
}

struct GroundsShelf: View {
    @ObservedObject var studio: Studio
    private var outside: Bool { studio.mode == .exterior }
    private var accent: Color { outside ? Ink.blue : Ink.green }
    private func button(_ name: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        ToolButton(tip: name, action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 19, weight: .medium)).foregroundStyle(accent).frame(
                    height: 24)
                Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }.frame(minWidth: 59, maxWidth: 83, minHeight: 53)
        }
    }
    private func add(_ title: String, _ category: Category) -> some View {
        button(title, category.icon) { studio.construction(category) }
    }
    private func tool(_ name: String, _ t: SiteTool) -> some View {
        button(name, t.icon) { studio.editor = .site(t) }
    }
    private var divider: some View { Separator(vertical: true).frame(height: 34).padding(.horizontal, 3) }
    var body: some View {
        HStack(spacing: 3) {
            if outside {
                tool("Fit roof", .roof)
                add("Shed roof", .shedRoof)
                tool("Clad wall", .skin)
                tool("Glazing", .infill)
                add("Soffit", .soffit)
                divider
                add("Deck", .deck)
                tool("Pergola", .pergola)
                add("Wall", .wall)
            } else {
                button("Grade", "mountain.2") {
                    studio.editor = .grade(studio.selected?.grade != nil ? studio.selected : nil)
                }
                add("Tree", .tree)
                add("Shrub", .shrub)
                tool("Plant row", .row)
                add("Hedge", .hedge)
                divider
                add("Paving", .paving)
                add("Lawn", .lawn)
                add("Bed", .bed)
                add("Fence", .fence)
                add("Retaining", .retainingWall)
            }
            divider
            button("Finishes", "paintpalette") { studio.editor = .lookbook }
                .disabled(studio.device == nil || studio.project.features.isEmpty)
            button("Takeoff", "list.bullet.rectangle") { studio.editor = .takeoff }
            button("Sheets", "doc.richtext") { studio.editor = .sheet }
            Spacer(minLength: 4)
            Menu {
                Button("Exterior perspective") {
                    studio.settings = .exterior(bounds: studio.bounds, aspect: studio.aspect)
                }
                Button("Site overhead") {
                    studio.settings.camera.perspective = false
                    studio.settings.style = .edged
                    studio.settings.section = nil
                    studio.angle(.top)
                }
                Divider()
                ForEach(RenderStyle.allCases) { style in Button(style.rawValue) { studio.settings.style = style } }
            } label: {
                Label("View", systemImage: "viewfinder").padding(.horizontal, 9).frame(height: 30).insetWell()
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.padding(.horizontal, 12).frame(height: 68).background(Ink.bar).disabled(studio.busy)
    }
}

struct GroundsEditor: View {
    @ObservedObject var studio: Studio
    let tool: SiteTool
    @State private var ridge: RoofSet
    @State private var row: PlantingRow
    @State private var kit: FixtureKit
    @State private var skinDepth = 22.0
    @State private var leftSide = false
    @State private var wallID: PartID?
    @State private var siding: Finish = .cedar
    @State private var infill = InfillKit()
    @State private var waiting = false
    @State private var snap = 100.0
    @State private var error: String?
    @State private var overview: [Point2] = []

    init(studio: Studio, tool: SiteTool) {
        self.studio = studio
        self.tool = tool
        let list = studio.project.building?.levels ?? Building().levels
        let level = list.first { $0.id == studio.selected?.component?.level } ?? list[0]
        var roof = RoofSet(level: level)
        if tool == .roof { try? roof.fit(studio.project) }
        _ridge = State(initialValue: roof)
        _row = State(initialValue: PlantingRow(level: level))
        _kit = State(initialValue: FixtureKit(level: level, kind: tool == .pergola ? .pergola : .sofa))
        let walls = studio.project.features.filter {
            $0.visible && $0.component?.category == .wall && $0.component?.level == level.id
        }
        let id = walls.first { $0.id == studio.selected?.id }?.id ?? walls.first?.id
        _wallID = State(initialValue: id)
    }
    private var level: Level { ridge.level }
    private var units: DrawingUnits { studio.project.units }
    private var source: [Feature] {
        studio.project.features.filter { $0.component?.level == level.id && $0.visible }
    }
    private var walls: [Feature] { source.filter { $0.component?.category == .wall } }
    private var wall: Feature? { walls.first { $0.id == wallID } }
    private var name: String {
        switch tool {
        case .fixture: kit.kind.rawValue
        case .row: row.finish.name + " planting"
        case .skin: "Cladding"
        case .infill: "Doors & glass"
        case .roof: "Roof & end walls"
        case .pergola: "Pergola"
        }
    }
    private func parts() throws -> [Feature] {
        switch tool {
        case .roof: return try ridge.parts()
        case .skin:
            guard let wall else { throw CADFailure("Add or show a wall on this level first.") }
            return [try wall.skin(inside: leftSide, thickness: skinDepth, finish: siding)]
        case .row:
            return try row.places().map { plant in
                var f = plant
                f.origin.z = studio.project.ground(at: f.xy, on: level.id) ?? level.elevation
                return f
            }
        case .infill:
            guard var wall else { throw CADFailure("Choose a wall with openings on this level.") }
            let host = wall.id
            let occupied = Set(
                studio.project.features.compactMap { $0.mount }.filter { $0.wallID == host }.map(\.apertureID))
            wall.component?.openings.removeAll { occupied.contains($0.id) }
            if wall.component?.openings.isEmpty == true && !occupied.isEmpty {
                throw CADFailure("All openings on this wall already have doors or glazing.")
            }
            return try infill.parts(for: wall)
        case .fixture, .pergola: return try kit.parts()
        }
    }
    private func changeLevel(_ id: PartID) {
        guard let level = studio.project.building?.levels.first(where: { $0.id == id }) else { return }
        ridge.level = level
        row.level = level
        kit.level = level
        wallID = walls.first?.id
        if tool == .roof { try? ridge.fit(studio.project) }
        waiting = false
        refit()
    }
    private func refit() {
        let nodes = source + ((try? parts()) ?? [])
        overview = nodes.flatMap { $0.planOutline(studio.scene) }
        if source.isEmpty { overview += [Point2(-5500, -4000), Point2(5500, 4000)] }
    }
    private var hints: String {
        switch tool {
        case .roof:
            "Click to place the center or fit the visible walls. Check the rectangular envelope before applying."
        case .skin: "Pick a wall and choose the face. Cutouts copy the current opening sizes."
        case .infill:
            "Pick a wall with openings. Place individual glazing panels or door leaves with a chosen hinge and angle."
        case .row:
            waiting
                ? "Pick the row end. The last center is placed on this point."
                : "Click the first and last plant centers or enter the two points."
        case .fixture, .pergola: "Click the placement center. Dimensions and rotation apply to the whole assembly."
        }
    }
    private func click(_ point: Point2) {
        error = nil
        let p = snap > 0 ? (point / snap).rounded(.toNearestOrAwayFromZero) * snap : point
        switch tool {
        case .roof: ridge.center = p
        case .skin, .infill:
            func distance(_ f: Feature) -> Double {
                let relative = point - f.xy
                return simd_length(
                    relative - f.direction * max(-f.size.x / 2, min(f.size.x / 2, dot(relative, f.direction))))
            }
            wallID = walls.min(by: { distance($0) < distance($1) })?.id
        case .row:
            if waiting { row.end = p } else { row.start = p }
            waiting.toggle()
        case .fixture, .pergola: kit.origin = p
        }
    }
    var body: some View {
        let parts = Result { try self.parts() }
        let shapes = (try? parts.get()) ?? []
        VStack(spacing: 0) {
            EditorHeader(icon: tool.icon, title: tool.rawValue, subtitle: hints)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Picker("Level", selection: Binding(get: { level.id }, set: changeLevel)) {
                            ForEach(studio.project.building?.levels ?? [level]) { Text($0.name).tag($0.id) }
                        }.frame(maxWidth: 192)
                        Spacer()
                        Picker("Snap", selection: $snap) {
                            ForEach([0.0, 10, 25.4, 100, 304.8], id: \.self) { n in
                                Text(n == 0 ? "Off" : units.length(n)).tag(n)
                            }
                        }.frame(width: 150)
                        Button("Fit", action: refit)
                    }.padding(12)
                    GeometryReader { geo in
                        let view = PlanTransform(points: overview, size: geo.size, inset: 36)
                        let original = source
                        let model = studio.scene
                        Canvas { ctx, _ in
                            func outline(_ p: Feature, _ color: Color, _ bold: Bool) {
                                var path = Path()
                                path.addLines(p.planOutline(model).map(view.screen))
                                path.closeSubpath()
                                ctx.fill(path, with: .color(color.opacity(bold ? 0.26 : 0.06)))
                                ctx.stroke(
                                    path, with: .color(color.opacity(bold ? 1 : 0.59)), lineWidth: bold ? 1.7 : 0.75)
                                if p.operation == .gable {
                                    var line = Path()
                                    line.move(to: view.screen(p.start))
                                    line.addLine(to: view.screen(p.end))
                                    ctx.stroke(
                                        line, with: .color(color), style: StrokeStyle(lineWidth: 1.1, dash: [6, 3]))
                                }
                            }
                            for f in original {
                                outline(
                                    f, f.id == wallID && (tool == .skin || tool == .infill) ? Ink.amber : Ink.hint,
                                    false)
                            }
                            for f in shapes { outline(f, tool == .row ? Ink.green : Ink.blue, true) }
                            if tool == .row {
                                var line = Path()
                                line.move(to: view.screen(row.start))
                                line.addLine(to: view.screen(row.end))
                                ctx.stroke(
                                    line, with: .color(Ink.green), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            }
                        }.background(Ink.canvas).contentShape(Rectangle()).clipped().onTapGesture {
                            click(view.world($0))
                        }
                    }
                    HStack {
                        Text("\(shapes.count) \(shapes.count == 1 ? "part":"parts")").monospacedDigit()
                        Spacer()
                        Text("Editable components after placement").foregroundStyle(Ink.hint)
                    }.font(.system(size: 11)).padding(12)
                }
                Separator(vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        switch tool {
                        case .roof: roofSettings
                        case .skin: claddingSettings
                        case .infill: infillSettings
                        case .row: rowSettings
                        case .fixture, .pergola: kitSettings
                        }
                        if case .failure(let issue) = parts {
                            Text(issue.localizedDescription).foregroundStyle(Ink.amber)
                        }
                        if let error { Text(error).foregroundStyle(Ink.amber) }
                    }.padding(16)
                }.frame(width: 298)
            }.frame(height: 461)
            EditorActions(studio: studio, primary: "Place " + name.lowercased(), enabled: !shapes.isEmpty && !waiting) {
                do {
                    var next = studio.project
                    try next.addAssembly(name, shapes, level: level)
                    studio.apply(next, label: "Place " + name, selecting: shapes.first?.id, fit: true, dismiss: true)
                } catch { self.error = error.localizedDescription }
            }
        }.frame(width: 924).onAppear(perform: refit)
    }
    private func finish(_ label: String, _ value: Binding<Finish>, _ choices: [Finish]) -> some View {
        HStack {
            FinishSample(finish: value.wrappedValue).frame(width: 32, height: 24).clipShape(
                RoundedRectangle(cornerRadius: 4))
            Picker(
                label,
                selection: Binding(
                    get: { value.wrappedValue.name },
                    set: { name in
                        if let f = choices.first(where: { $0.name == name }) { value.wrappedValue = f }
                    })
            ) { ForEach(choices, id: \.name) { f in Text(f.name).tag(f.name) } }
        }
    }
    private var roofSettings: some View {
        Group {
            Button("Fit visible walls") {
                do {
                    try ridge.fit(studio.project)
                    error = nil
                    refit()
                } catch { self.error = error.localizedDescription }
            }
            LengthField("Ridge length", $ridge.length, units)
            LengthField("Span", $ridge.span, units)
            LengthField("Wall top", $ridge.eaves, units)
            LengthField("Overhang", $ridge.overhang, units)
            ScalarField(title: "Pitch", value: ridge.pitch, suffix: " / 12") { ridge.pitch = $0 }
            LengthField("Vertical build-up", $ridge.thickness, units)
            Readout(
                label: "Sloping area",
                value: (ridge.area / Basis.area.factor(units)).display(2) + " " + Basis.area.symbol(units))
            finish("Roof", $ridge.material, [.seam, .slate, .clay, .copper])
            Toggle("Include gable ends", isOn: $ridge.gables)
            if ridge.gables {
                LengthField("End thickness", $ridge.wallDepth, units)
                finish("Gables", $ridge.infill, [.cedar, .whiteLap, .masonry, .plaster])
            }
            Separator()
            LengthField("Center X", $ridge.center.x, units)
            LengthField("Center Y", $ridge.center.y, units)
            ScalarField(title: "Rotation", value: ridge.yaw, suffix: "°") { ridge.yaw = $0 }
        }
    }
    private var claddingSettings: some View {
        Group {
            Picker("Wall", selection: $wallID) {
                if walls.isEmpty { Text("No walls").tag(PartID?.none) }
                ForEach(walls) { Text($0.name).tag(Optional($0.id)) }
            }
            Picker("Face", selection: $leftSide) {
                Text("Left").tag(true)
                Text("Right").tag(false)
            }.pickerStyle(.segmented)
            Text("Viewed from the start toward the end of the wall. The blue line shows the cladding position.").font(
                .callout
            ).foregroundStyle(Ink.hint)
            LengthField("Thickness", $skinDepth, units)
            finish("Material", $siding, [.cedar, .whiteLap, .masonry, .plaster, .concrete, .graphite])
            Readout(label: "Rough openings", value: String(wall?.component?.openings.count ?? 0))
            Text("Review the layer after changing the original wall. Joints and returns are separate details.").font(
                .callout
            ).foregroundStyle(Ink.hint)
        }
    }
    private var infillSettings: some View {
        Group {
            Picker("Wall", selection: $wallID) {
                if walls.isEmpty { Text("No walls").tag(PartID?.none) }
                ForEach(walls) { f in
                    Text(f.name + "  (" + String(f.component?.openings.count ?? 0) + ")").tag(Optional(f.id))
                }
            }
            LengthField("Reveal", $infill.frame, units)
            Toggle("Window panes", isOn: $infill.windows)
            if infill.windows {
                finish("Glass", $infill.pane, [.glass, .tinted])
                LengthField("Thickness", $infill.paneThickness, units)
            }
            Separator()
            Toggle("Door leaves", isOn: $infill.doors)
            if infill.doors {
                finish("Leaf", $infill.leaf, [.oak, .walnut, .cream, .ink, .cedar])
                Picker("Hinge", selection: $infill.hingeAtStart) {
                    Text("Start").tag(true)
                    Text("End").tag(false)
                }.pickerStyle(.segmented)
                ScalarField(title: "Swing", value: infill.openAngle, suffix: "°") { infill.openAngle = $0 }
                Slider(value: $infill.openAngle, in: -180...180, step: 5)
            }
            Text(
                "The reveal leaves space for an independent frame. Review the fit after wall edits. Use Photoreal to see glass transmission."
            )
            .font(.callout).foregroundStyle(Ink.hint)
        }
    }
    private var rowSettings: some View {
        Group {
            Picker("Planting", selection: $row.type) {
                Text("Trees").tag(Category.tree)
                Text("Shrubs").tag(Category.shrub)
            }
            .onChange(of: row.type) { _, kind in
                row.height = kind.defaults.z
                row.spread = kind.defaults.x
                row.spacing = kind.defaults.x * 1.15
                row.finish = kind.finish
            }
            finish("Foliage", $row.finish, [.boxwood, .olive, .maple])
            LengthField("Spread", $row.spread, units)
            LengthField("Height", $row.height, units)
            LengthField("Max spacing", $row.spacing, units)
            if let parts = try? row.places() {
                let actual = simd_distance(row.start, row.end) / Double(parts.count - 1)
                Readout(label: "Actual spacing", value: units.length(actual))
                if actual < row.spread { Text("Canopies overlap at this spacing.").foregroundStyle(Ink.amber) }
            }
            Separator()
            LengthField("Start X", $row.start.x, units)
            LengthField("Start Y", $row.start.y, units)
            LengthField("End X", $row.end.x, units)
            LengthField("End Y", $row.end.y, units)
            if waiting { Button("Finish with entered points") { waiting = false } }
        }
    }
    private var kitSettings: some View {
        Group {
            if tool == .fixture {
                Picker("Style", selection: $kit.kind) {
                    ForEach(FixtureKit.Kind.allCases.filter { $0 != .pergola }) { Text($0.rawValue).tag($0) }
                }.onChange(of: kit.kind) { _, kind in
                    let origin = kit.origin
                    let yaw = kit.yaw
                    kit = FixtureKit(level: level, kind: kind)
                    kit.origin = origin
                    kit.yaw = yaw
                }
            }
            finish("Finish", $kit.finish, [.teak, .walnut, .oak, .linenFabric, .indigo, .cream, .sage])
            LengthField("Width", $kit.size.x, units)
            LengthField("Depth", $kit.size.y, units)
            LengthField("Height", $kit.size.z, units)
            Separator()
            LengthField("Center X", $kit.origin.x, units)
            LengthField("Center Y", $kit.origin.y, units)
            ScalarField(title: "Rotation", value: kit.yaw, suffix: "°") { kit.yaw = $0 }
            if kit.kind != .pergola {
                Text("The main part represents one item in the takeoff. Auxiliary parts are modeled separately.").font(
                    .callout
                ).foregroundStyle(Ink.hint)
            }
        }
    }
}
