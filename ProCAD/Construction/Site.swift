import SwiftUI
import simd

struct ConstructionShelf: View {
    @ObservedObject var studio: Studio
    private func tool(_ name: String, _ icon: String, active: Bool = false, _ action: @escaping () -> Void) -> some View
    {
        ToolButton(active: active, tip: name, action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).symbolRenderingMode(.hierarchical).font(.system(size: 20, weight: .medium))
                    .foregroundStyle(Ink.blue).frame(height: 24)
                Text(name).lineLimit(1).font(.system(size: 11, weight: .medium))
            }.frame(minWidth: 51, maxWidth: 75, minHeight: 53)
        }
    }
    private var divider: some View { Separator(vertical: true).frame(height: 36).padding(.horizontal, 4) }
    var body: some View {
        HStack(spacing: 3) {
            tool("Plan", "map") { studio.importPlan() }
            tool("Levels", "square.3.layers.3d") { studio.editor = .levels }
            divider
            tool("Wall", "rectangle.split.3x1") { studio.construction(.wall) }
            tool("Opening", "door.left.hand.open") {
                if let f = studio.selected, f.operation == .wall {
                    studio.editor = .openings(f)
                } else {
                    studio.problem = "Select a wall to add or edit a door or window opening."
                }
            }
            tool("Slab", "square.3.layers.3d.bottom.filled") { studio.construction(.slab) }
            tool("Footing", "square.stack.3d.down.right") { studio.construction(.footing) }
            divider
            tool("Column", "building.columns") { studio.construction(.column) }
            tool("Beam", "rectangle") { studio.construction(.beam) }
            tool("I-beam", "textformat.size") { studio.construction(.girder) }
            tool("Framing", "rectangle.split.3x1.fill") { studio.construction(.joist, array: true) }
            divider
            tool("Measure", "ruler", active: studio.measuring) { studio.setMeasure(!studio.measuring) }
            tool("Review", "checklist") { studio.editor = .review(.coordination) }
            tool("Takeoff", "list.bullet.rectangle") { studio.editor = .takeoff }
            tool("Sheets", "doc.richtext") { studio.editor = .sheet }
            Spacer(minLength: 4)
            Menu {
                ForEach(RenderStyle.allCases) { style in Button(style.rawValue) { studio.settings.style = style } }
            } label: {
                Label(studio.settings.style.rawValue, systemImage: studio.settings.style.icon).padding(.horizontal, 9)
                    .frame(height: 30).insetWell()
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.padding(.horizontal, 12).frame(height: 68).background(Ink.bar).disabled(studio.busy)
    }
}

struct ComponentInspector: View {
    @ObservedObject var studio: Studio
    let part: Feature
    private var units: DrawingUnits { studio.project.units }
    var body: some View {
        if let c = part.component {
            VStack(alignment: .leading, spacing: 10) {
                SectionTag(c.category.rawValue)
                Readout(label: "Level", value: studio.project.building?.levels.first { $0.id == c.level }?.name ?? "—")
                Readout(
                    label: "Length",
                    value: units.length(
                        part.operation.usesSketch
                            ? (studio.body.map { $0.maxPoint.x - $0.minPoint.x } ?? part.size.x) : part.size.x))
                Readout(
                    label: "Width",
                    value: units.length(
                        part.operation.usesSketch
                            ? (studio.body.map { $0.maxPoint.y - $0.minPoint.y } ?? part.size.y) : part.size.y))
                Readout(
                    label: c.category.roof ? "Rise" : (c.category == .terrain ? "Base depth" : "Height"),
                    value: units.length(part.size.z))
                if let grid = part.grade {
                    Readout(label: "Survey", value: "\(grid.columns) × \(grid.rows)")
                    Readout(label: "Surface", value: grid.proposed ? "Proposed" : "Existing")
                }
                if c.category.roof {
                    Readout(label: "Pitch", value: (part.roofPitch * 12).display(2) + " / 12")
                    Readout(
                        label: "Sloped area",
                        value: (part.slopedArea / Basis.area.factor(units)).display(2) + " " + Basis.area.symbol(units))
                }
                if c.category.plant {
                    Text("Planting envelope · circular spread").font(.callout).foregroundStyle(Ink.hint)
                }
                Readout(label: "Base Z", value: units.length(part.origin.z))
                Button {
                    if part.grade != nil {
                        studio.editor = .grade(part)
                    } else if part.operation.usesSketch {
                        studio.editSketch()
                    } else {
                        studio.editor = .component(part, false)
                    }
                } label: {
                    Label("Edit component", systemImage: "pencil").frame(maxWidth: .infinity)
                }
                if part.operation == .wall {
                    if let body = studio.scene?.body(part.id) {
                        Readout(
                            label: "Net wall area",
                            value: (body.volume / part.size.y / Basis.area.factor(units)).display() + " "
                                + Basis.area.symbol(units))
                    }
                    Button {
                        studio.editor = .openings(part)
                    } label: {
                        Label("Openings (\(c.openings.count))", systemImage: "door.left.hand.open").frame(
                            maxWidth: .infinity)
                    }
                }
                if let section = SectionProperties(part) {
                    Separator()
                    SectionTag("Section geometry")
                    Readout(label: "Area", value: section.area.display(2) + " mm²")
                    Readout(label: "Iₓ", value: section.ix.display(1) + " mm⁴")
                    Readout(label: "Iᵧ", value: section.iy.display(1) + " mm⁴")
                    Text("Centroidal axes · ideal cross section").font(.system(size: 11)).foregroundStyle(Ink.hint)
                }
            }.padding(15)
            Separator()
        }
    }
}

/// An architectural input stores mm and accepts explicit units in either mode.
struct LengthField: View {
    let title: String
    @Binding var value: Double
    let units: DrawingUnits
    @State private var text = ""
    @State private var invalid = false
    @FocusState private var editing: Bool
    @State private var original = 0.0
    init(_ title: String, _ value: Binding<Double>, _ units: DrawingUnits) {
        self.title = title
        _value = value
        self.units = units
    }
    private func refresh() {
        text = units.length(value)
        invalid = false
    }
    var body: some View {
        HStack(spacing: 6) {
            Text(title).foregroundStyle(Ink.hint).lineLimit(1)
            Spacer(minLength: 1)
            TextField(title, text: $text)
                .textFieldStyle(.plain).multilineTextAlignment(.trailing).monospacedDigit()
                .padding(.horizontal, 8).frame(width: 126, height: 26).insetWell()
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(invalid ? Color.red : editing ? Ink.blue : .clear))
                .focused($editing)
                .onChange(of: text) { _, new in
                    guard editing else { return }
                    if new == units.length(original) {
                        value = original
                        invalid = false
                        return
                    }
                    if let n = try? units.parse(new), abs(n) <= 1e9 {
                        value = n
                        invalid = false
                    } else {
                        value = original
                        invalid = true
                    }
                }
                .preference(key: InvalidNumber.self, value: invalid)
                .onChange(of: editing) { _, now in
                    if now { original = value } else if !invalid { refresh() }
                }
                .onChange(of: value, initial: true) { _, _ in if !editing { refresh() } }
                .onChange(of: units) { _, _ in refresh() }
                .onSubmit { if !invalid { editing = false } }
                .onExitCommand {
                    value = original
                    text = units.length(original)
                    invalid = false
                    editing = false
                }
                .help(
                    "Explicit mm, cm, m, ft, in or feet and fractional inches. Bare numbers use \(units == .metric ? "mm" : "feet")."
                )
        }
    }
}

struct PlanTransform {
    let center: Point2
    let scale: Double
    let size: CGSize
    init(points: [Point2], size: CGSize, inset: Double = 32) {
        self.size = size
        let low = points.reduce(points.first ?? .zero, simd_min)
        let high = points.reduce(points.first ?? .zero, simd_max)
        center = (low + high) / 2
        scale = max(
            1e-12,
            min((size.width - 2 * inset) / max(1, high.x - low.x), (size.height - 2 * inset) / max(1, high.y - low.y)))
    }
    func screen(_ p: Point2) -> CGPoint {
        let q = (p - center) * scale
        return CGPoint(x: size.width / 2 + q.x, y: size.height / 2 - q.y)
    }
    func world(_ p: CGPoint) -> Point2 { center + Point2(p.x - size.width / 2, size.height / 2 - p.y) / scale }
}

struct ComponentEditor: View {
    @ObservedObject var studio: Studio
    @State var part: Feature
    let array: Bool
    @State private var count = 8
    @State private var spacing = 400.0
    @State private var pending: Point2?
    @State private var grid = 100.0
    @State private var orthogonal = true
    @State private var overview: [Point2] = []
    private var existing: Bool { studio.project[part.id] != nil }
    private var site: Building {
        studio.project.building ?? Building(levels: [Level(id: part.component!.level, name: "Level 1", elevation: 0)])
    }
    private var level: Level { site.levels.first { $0.id == part.component?.level } ?? site.levels[0] }
    private var category: Category { part.component!.category }
    private var units: DrawingUnits { site.units }
    private var layout: [Feature] {
        studio.project.features.filter {
            $0.component?.level == part.component?.level && $0.id != part.id && $0.visible
        }
    }
    private var preview: [Feature] {
        if !array { return [part] }
        return (try? FramingRun(first: part, count: count, spacing: spacing).members()) ?? [part]
    }
    private var clickHint: String {
        if [.stud, .column].contains(category) || category.plant || array { return "Click to place the center." }
        if category.lengthwise { return pending == nil ? "Click centerline start, then end." : "Click centerline end." }
        return pending == nil ? "Click two opposite corners." : "Click the opposite corner."
    }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: category.icon,
                title: array ? "Framing layout" : (existing ? "Edit " : "Add ") + category.rawValue.lowercased(),
                subtitle:
                    "\(clickHint) Existing corners and endpoints snap within 8 points. Enter exact dimensions at right."
            )
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Toggle("Ortho", isOn: $orthogonal).disabled(!category.lengthwise)
                        Picker("Snap", selection: $grid) {
                            ForEach([0.0, 10, 25.4, 100, 304.8, 500], id: \.self) { v in
                                Text(v == 0 ? "Off" : units.length(v)).tag(v)
                            }
                        }.frame(width: 168)
                        Spacer()
                        Button("Reset point") { pending = nil }.disabled(pending == nil)
                        Button("Fit", action: fit)
                    }.padding(11)
                    GeometryReader { geo in
                        let t = PlanTransform(points: overview, size: geo.size, inset: 54)
                        Canvas { ctx, _ in draw(&ctx, t) }
                            .background(Ink.canvas).contentShape(Rectangle()).clipped()
                            .onTapGesture { p in place(p, t) }
                    }
                    HStack {
                        Text("PLAN  ·  " + level.name)
                        Spacer()
                        Text(units == .metric ? "Input in mm" : "Input in ft or 8′ 6 1/2″")
                    }.font(.system(size: 11)).foregroundStyle(Ink.hint).padding(12)
                }
                Separator(vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("Component name", text: $part.name).textFieldStyle(.roundedBorder)
                        Picker("Level", selection: Binding(get: { level.id }, set: move)) {
                            ForEach(site.levels) { l in Text(l.name).tag(l.id) }
                        }
                        if array {
                            Picker(
                                "Member",
                                selection: Binding(
                                    get: { category },
                                    set: { c in
                                        let old = part.origin
                                        part = .part(c, level: level)
                                        part.origin.x = old.x
                                        part.origin.y = old.y
                                        fit()
                                    })
                            ) {
                                Text("Joists").tag(Category.joist)
                                Text("Studs").tag(Category.stud)
                            }
                            Stepper("\(count) members", value: $count, in: 1...500)
                            LengthField("Centers", $spacing, units)
                        }
                        Separator()
                        SectionTag("Dimensions")
                        if category.plant {
                            LengthField(
                                "Spread",
                                Binding(
                                    get: { part.size.x },
                                    set: {
                                        part.size.x = $0
                                        part.size.y = $0
                                    }), units)
                        } else {
                            LengthField(
                                category == .stud || category == .gableEnd ? "Thickness" : "Length", $part.size.x, units
                            )
                            LengthField(part.operation == .wall ? "Thickness" : "Width", $part.size.y, units)
                        }
                        LengthField(
                            category == .slab || category.planarFinish
                                ? "Thickness" : (category.roof ? "Rise" : "Height"), $part.size.z, units)
                        if category.roof {
                            LengthField("Vertical build-up", $part.parameter, units)
                            if part.size.y > 0 {
                                Readout(label: "Pitch", value: (part.roofPitch * 12).display(2) + " / 12")
                            }
                        }
                        if category.landscape || category.exterior || category.interior {
                            let finishes = Finish.sorted(for: category)
                            Picker(
                                "Finish",
                                selection: Binding(
                                    get: { part.finish.name },
                                    set: { name in
                                        if let material = finishes.first(where: { $0.name == name }) {
                                            part.finish = material
                                        }
                                    })
                            ) {
                                if !finishes.contains(where: { $0.name == part.finish.name }) {
                                    Text(part.finish.name).tag(part.finish.name)
                                }
                                ForEach(finishes, id: \.name) { f in Text(f.name).tag(f.name) }
                            }
                        }
                        if category == .girder {
                            LengthField("Web", $part.parameter, units)
                            LengthField("Flange", $part.shift.x, units)
                        }
                        Separator()
                        SectionTag("Placement")
                        LengthField("Center X", $part.origin.x, units)
                        LengthField("Center Y", $part.origin.y, units)
                        LengthField(
                            "Base offset",
                            Binding(
                                get: { part.origin.z - level.elevation }, set: { part.origin.z = level.elevation + $0 }),
                            units)
                        ScalarField(title: "Rotation", value: part.rotation, suffix: "°") { part.rotation = $0 }
                        if category.plant, let z = studio.project.ground(at: part.xy, on: level.id) {
                            Button("Set base to grade · " + units.length(z)) { part.origin.z = z }
                        }
                        if category == .wall {
                            Text("Edit openings after placing the wall. Offsets run from the marked start.")
                                .font(.system(size: 11)).foregroundStyle(Ink.hint).fixedSize(
                                    horizontal: false, vertical: true)
                        }
                    }.padding(15)
                }.frame(width: 266)
            }.frame(height: 453).disabled(studio.busy)
            EditorActions(
                studio: studio, primary: array ? "Place framing" : (existing ? "Apply changes" : "Place component"),
                enabled: pending == nil && !part.name.isEmpty && part.size.min() > 0
            ) {
                do {
                    let members = array ? try FramingRun(first: part, count: count, spacing: spacing).members() : [part]
                    studio.putComponents(members, level: level)
                } catch { studio.problem = error.localizedDescription }
            }
        }.frame(width: 930).onAppear { fit() }
    }
    private func move(_ id: PartID) {
        guard let next = site.levels.first(where: { $0.id == id }) else { return }
        part.origin.z += next.elevation - level.elevation
        part.component?.level = next.id
        pending = nil
        fit()
    }
    private func fit() {
        overview = (layout + preview).flatMap { $0.planOutline(studio.scene) }
        if layout.isEmpty { overview += [Point2(-3000, -2200), Point2(3000, 2200)] }
    }
    private func place(_ p: CGPoint, _ t: PlanTransform) {
        let raw = t.world(p)
        var target = grid > 0 ? (raw / grid).rounded(.toNearestOrAwayFromZero) * grid : raw
        var distance = 8 / t.scale
        for f in layout {
            for v in [f.start, f.end] + f.planOutline(studio.scene) where simd_distance(raw, v) < distance {
                distance = simd_distance(raw, v)
                target = v
            }
        }
        if [.stud, .column].contains(category) || category.plant || array {
            part.origin.x = target.x
            part.origin.y = target.y
        } else if let a = pending {
            if category.lengthwise && orthogonal {
                if abs(a.x - target.x) > abs(a.y - target.y) { target.y = a.y } else { target.x = a.x }
            }
            part.anchor(a, target)
            pending = nil
        } else {
            pending = target
        }
    }
    private func draw(_ ctx: inout GraphicsContext, _ t: PlanTransform) {
        func polygon(_ f: Feature, active: Bool) {
            var path = Path()
            path.addLines(f.planOutline(studio.scene).map(t.screen))
            path.closeSubpath()
            let ink = active ? Ink.blue : Ink.hint
            ctx.fill(path, with: .color(ink.opacity(active ? 0.42 : 0.12)))
            ctx.stroke(path, with: .color(ink), lineWidth: active ? 1.7 : 1)
            if active && category.lengthwise {
                let p = t.screen(f.start)
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)), with: .color(Ink.amber))
            }
        }
        for f in layout { polygon(f, active: false) }
        for f in preview { polygon(f, active: true) }
        if let pending {
            let p = t.screen(pending)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(Ink.green))
        }
    }
}
