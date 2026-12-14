import SwiftUI

struct OpeningEditor: View {
    @ObservedObject var studio: Studio
    @State var wall: Feature
    @State private var index = 0
    private var openings: [Aperture] { wall.component?.openings ?? [] }
    private var units: DrawingUnits { studio.project.units }
    private var usable: Bool {
        for (i, o) in openings.enumerated() {
            if o.start <= 0 || o.width <= 0 || o.height <= 0 || o.sill < 0 || o.start + o.width >= wall.size.x
                || o.sill + o.height >= wall.size.z
            {
                return false
            }
            for b in openings.prefix(i) {
                if o.start <= b.start + b.width && b.start <= o.start + o.width && o.sill <= b.sill + b.height
                    && b.sill <= o.sill + o.height
                {
                    return false
                }
            }
        }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "door.left.hand.open", title: "Openings · " + wall.name,
                subtitle:
                    "Wall elevation from local start to end. Sizes are rough openings through the full wall thickness.")
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Button("Add door") { add(.door) }
                        Button("Add window") { add(.window) }
                        Spacer()
                        Text("\(openings.count) / 64").foregroundStyle(Ink.hint)
                    }.padding(12).disabled(openings.count >= 64)
                    GeometryReader { geo in
                        Canvas { ctx, size in draw(&ctx, size) }
                            .background(Ink.canvas).contentShape(Rectangle()).clipped()
                            .onTapGesture { p in
                                if let i = openings.indices.first(where: { rect(openings[$0], geo.size).contains(p) }) {
                                    index = i
                                }
                            }
                    }
                    HStack {
                        Text("Length  " + units.length(wall.size.x))
                        Spacer()
                        Text("Height  " + units.length(wall.size.z))
                    }.font(.system(size: 12)).foregroundStyle(Ink.hint).padding(12)
                }
                Separator(vertical: true)
                VStack(alignment: .leading, spacing: 14) {
                    if openings.indices.contains(index) {
                        let o = openings[index]
                        Picker("Opening", selection: $index) {
                            ForEach(openings.indices, id: \.self) { i in
                                Text("\(i+1) · " + openings[i].kind.rawValue).tag(i)
                            }
                        }
                        Separator()
                        LengthField("From start", field(\.start), units)
                        LengthField("Width", field(\.width), units)
                        LengthField("Height", field(\.height), units)
                        if o.kind == .window { LengthField("Sill", field(\.sill), units) }
                        Button("Remove opening", role: .destructive) {
                            wall.component?.openings.remove(at: index)
                            index = max(0, min(index, openings.count - 1))
                        }
                        if !usable {
                            Text("Openings must be inside the wall with clear space between them.").foregroundStyle(
                                Ink.amber
                            ).fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text("Add a door or window to set dimensions.").foregroundStyle(Ink.hint)
                    }
                    Spacer()
                }.padding(16).frame(width: 252)
            }.frame(height: 362)
            EditorActions(studio: studio, primary: "Apply openings", enabled: usable) {
                studio.edit(wall, label: "Edit wall openings", dismiss: true)
            }
        }.frame(width: 866)
            .onAppear {
                if let link = studio.selected?.mount, link.wallID == wall.id,
                    let found = openings.firstIndex(where: { $0.id == link.apertureID })
                {
                    index = found
                }
            }
    }
    private func field(_ key: WritableKeyPath<Aperture, Double>) -> Binding<Double> {
        let i = index
        return Binding(
            get: { openings.indices.contains(i) ? openings[i][keyPath: key] : 0 },
            set: { n in
                if openings.indices.contains(i) { wall.component?.openings[i][keyPath: key] = n }
            })
    }
    private func add(_ kind: Aperture.Kind) {
        let all = openings.sorted { $0.start < $1.start }
        var cursor = 0.0
        var gap = (a: 0.0, width: 0.0)
        for item in all {
            if item.start - cursor > gap.width { gap = (cursor, item.start - cursor) }
            cursor = max(cursor, item.start + item.width)
        }
        if wall.size.x - cursor > gap.width { gap = (cursor, wall.size.x - cursor) }
        let w = min(kind == .door ? 900.0 : 1200.0, gap.width * 0.72)
        let z = kind == .door ? 0.0 : min(wall.size.z * 0.33, 900.0)
        let h = min(kind == .door ? 2100.0 : 1300.0, (wall.size.z - z) * 0.85)
        wall.component?.openings.append(
            Aperture(kind: kind, start: gap.a + (gap.width - w) / 2, width: w, height: h, sill: z))
        index = max(0, openings.count - 1)
    }
    private func transform(_ size: CGSize) -> PlanTransform {
        PlanTransform(points: [.zero, Point2(wall.size.x, wall.size.z)], size: size, inset: 39)
    }
    private func rect(_ o: Aperture, _ size: CGSize) -> CGRect {
        let t = transform(size)
        let point = t.screen(Point2(o.start, o.sill + o.height))
        return CGRect(x: point.x, y: point.y, width: o.width * t.scale, height: o.height * t.scale)
    }
    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let t = transform(size)
        let origin = t.screen(Point2(0, wall.size.z))
        let box = CGRect(origin: origin, size: CGSize(width: wall.size.x * t.scale, height: wall.size.z * t.scale))
        ctx.fill(Path(box), with: .color(Ink.hint.opacity(0.27)))
        ctx.stroke(Path(box), with: .color(Ink.text), lineWidth: 1)
        for (i, o) in openings.enumerated() {
            let r = rect(o, size)
            ctx.fill(Path(r), with: .color(Ink.canvas))
            ctx.stroke(Path(r), with: .color(usable ? (i == index ? Ink.amber : Ink.blue) : .red), lineWidth: 2)
            ctx.draw(
                Text(String(i + 1)).font(.system(size: 12, weight: .semibold)).foregroundColor(Ink.text),
                at: CGPoint(x: r.midX, y: r.midY))
        }
        ctx.draw(
            Text("START").font(.system(size: 10, weight: .medium)).foregroundColor(Ink.amber),
            at: CGPoint(x: box.minX, y: box.maxY + 17))
    }
}

struct LevelEditor: View {
    @ObservedObject var studio: Studio
    @State var site: Building
    @State private var scope: PartID?
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "square.3.layers.3d", title: "Levels & units",
                subtitle: "Editing an elevation moves all components on that level, preserving their base offsets.")
            VStack(alignment: .leading, spacing: 14) {
                Picker("Site dimensions", selection: $site.units) {
                    ForEach(DrawingUnits.allCases, id: \.self) { u in Text(u.rawValue).tag(u) }
                }.pickerStyle(.segmented)
                Separator()
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach($site.levels) { $level in
                            HStack {
                                TextField("Level name", text: $level.name).textFieldStyle(.roundedBorder)
                                LengthField("Elevation", $level.elevation, site.units).frame(width: 195)
                                Glyph(icon: "minus.circle", tip: "Remove empty level") {
                                    let id = level.id
                                    site.levels.removeAll { $0.id == id }
                                    if scope == id { scope = nil }
                                }.disabled(
                                    site.levels.count <= 1
                                        || studio.project.features.contains { $0.levelID == level.id }
                                        || studio.project.tracing?.level == level.id
                                        || studio.project.drawings?.pages.contains(where: { $0.levelID == level.id })
                                            == true
                                )
                            }
                        }
                    }
                }.frame(height: 172)
                Button("Add level") {
                    let top = site.levels.map(\.elevation).max() ?? 0
                    site.levels.append(Level(name: "Level \(site.levels.count+1)", elevation: top + 3000))
                }.disabled(site.levels.count >= 128)
                Picker("Visible components", selection: $scope) {
                    Text("Keep current visibility").tag(PartID?.none)
                    Text("All levels").tag(Optional(PartID(0)))
                    ForEach(site.levels) { l in Text("Only " + l.name).tag(Optional(l.id)) }
                }
            }.padding(18)
            EditorActions(studio: studio, primary: "Apply levels") {
                var next = studio.project
                do {
                    try site.validate()
                    let changes = next.building?.levels ?? []
                    for l in site.levels where changes.contains(where: { $0.id == l.id && $0.elevation != l.elevation })
                    {
                        try next.setElevation(l.id, to: l.elevation)
                    }
                    next.building = site
                    if let scope {
                        for i in next.features.indices {
                            if let l = next.features[i].levelID {
                                next.features[i].visible = scope == 0 || l == scope
                            }
                        }
                    }
                    studio.apply(next, label: "Change levels", fit: true, dismiss: true)
                } catch { studio.problem = error.localizedDescription }
            }
        }.frame(width: 502)
    }
}
