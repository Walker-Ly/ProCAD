import SwiftUI
import simd

struct PlanEditor: View {
    enum Tool: String, CaseIterable {
        case remove = "Remove"
        case draw = "Trace wall"
        case calibrate = "Calibrate"
    }
    @ObservedObject var studio: Studio
    @State var drawing: PlanDrawing
    @State private var layer: String?
    @State private var scale = 0.0
    @State private var height = 2700.0
    @State private var thickness = 150.0
    @State private var slab = true
    @State private var walkAfter = false
    @State private var keepReference = false
    @State private var availableDoors: [DoorGap] = []
    @State private var approved = Set<DoorGap.ID>()
    @State private var doorHeight = 2100.0
    @State private var reviewing = false
    private struct DoorRequest: Equatable {
        let lines: [PlanSegment]
        let scale: Double
    }
    @State private var options = true
    @State private var floorFinish = Finish.oakBoards
    @State private var selected: Set<UUID> = []
    @State private var manual: [PlanSegment] = []
    @State private var points: [Point2] = []
    @State private var tool = Tool.remove
    @State private var known = 3000.0
    @State private var loading = false
    @State private var orthogonal = true

    private var candidates: [PlanSegment] {
        drawing.segments.filter { layer == nil || $0.layer == layer } + manual
    }
    private var chosen: [PlanSegment] { candidates.filter { selected.contains($0.id) } }
    private var valid: Bool { !chosen.isEmpty && scale > 0 && thickness > 0 && height > 0 && !loading }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "square.stack.3d.up", title: "PlanLift  ·  \(drawing.name)",
                subtitle:
                    "Confirm wall centerlines, drawing scale and elevations. Each accepted segment becomes an editable wall."
            )
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack {
                        Picker("Tool", selection: $tool) {
                            ForEach(Tool.allCases, id: \.self) { tool in Text(tool.rawValue).tag(tool) }
                        }.pickerStyle(.segmented).labelsHidden().frame(width: 285)
                            .onChange(of: tool) { _, _ in points = [] }
                        Spacer()
                        if drawing.pages > 1 {
                            Stepper(
                                "Page \(drawing.page) of \(drawing.pages)",
                                value: Binding(get: { drawing.page }, set: load), in: 1...drawing.pages
                            ).fixedSize()
                        }
                        Button("All") { selected = Set(candidates.map(\.id)) }
                        Button("Clear") { selected.removeAll() }
                    }.padding(12)
                    Separator()
                    GeometryReader { geo in
                        Canvas { ctx, size in preview(&ctx, size) }
                            .background(Color(red: 0.91, green: 0.93, blue: 0.96))
                            .contentShape(Rectangle()).onTapGesture { pt in click(pt, geo.size) }
                    }
                    Separator()
                    HStack {
                        Circle().fill(Ink.blue).frame(width: 7, height: 7)
                        Text("\(chosen.count-approved.count) walls · \(approved.count) doors")
                        Spacer()
                        Text(hint).lineLimit(2).multilineTextAlignment(.trailing)
                    }.font(.system(size: 11)).foregroundStyle(Ink.hint).padding(12)
                }
                Separator(vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        if drawing.image == nil {
                            Picker("Layer", selection: $layer) {
                                Text("All layers").tag(String?.none)
                                ForEach(drawing.layers, id: \.self) { l in Text(l).tag(Optional(l)) }
                            }.onChange(of: layer) { _, _ in selected = Set(candidates.map(\.id)) }
                        }
                        SectionTag("Scale")
                        ScalarField(title: drawing.image == nil ? "mm / unit" : "mm / pixel", value: scale, suffix: "")
                        { scale = $0 }
                        if tool == .calibrate {
                            ScalarField(title: "Known span", value: known) { known = $0 }
                            Button("Set from two points") {
                                let distance = simd_distance(points[0], points[1])
                                if distance > 0 {
                                    scale = known / distance
                                    tool = .remove
                                }
                            }.disabled(points.count != 2 || known <= 0)
                        } else {
                            Button("Calibrate on drawing") { tool = .calibrate }
                        }
                        if scale <= 0 { Text("Set a scale to continue.").foregroundStyle(Ink.amber) }
                        Button("Open as 2D reference") {
                            do { studio.buildPlan(try drawing.referenceModel(scale: scale)) } catch {
                                studio.problem = error.localizedDescription
                            }
                        }.disabled(scale <= 0)
                        if tool == .draw { Toggle("Horizontal or vertical", isOn: $orthogonal) }
                        Separator()
                        SectionTag("Construction")
                        ScalarField(title: "Wall height", value: height) { height = $0 }
                        ScalarField(title: "Thickness", value: thickness) { thickness = $0 }
                        if !availableDoors.isEmpty {
                            DisclosureGroup("Door gaps (\(availableDoors.count))", isExpanded: $reviewing) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Orange gaps are candidates. Confirm each opening before building a header.")
                                        .font(.system(size: 11)).foregroundStyle(Ink.hint)
                                    ScalarField(title: "Door height", value: doorHeight) { doorHeight = $0 }
                                    HStack {
                                        Button("Accept all") { approved = Set(availableDoors.map(\.id)) }
                                        Button("Clear") { approved.removeAll() }
                                    }.controlSize(.small)
                                    ForEach(Array(availableDoors.enumerated()), id: \.element.id) { i, gap in
                                        Toggle(
                                            "D\(i+1)   ·   \(gap.width.display(1)) mm",
                                            isOn: Binding(
                                                get: { approved.contains(gap.id) },
                                                set: { v in
                                                    if v { approved.insert(gap.id) } else { approved.remove(gap.id) }
                                                }))
                                    }
                                }.padding(.top, 8)
                            }
                        }
                        Toggle("Add 150 mm rectangular slab", isOn: $slab)
                        if slab {
                            Picker(
                                "Slab finish",
                                selection: Binding(
                                    get: { floorFinish.name },
                                    set: { name in
                                        if let f = Finish.library.first(where: { $0.name == name }) { floorFinish = f }
                                    })
                            ) {
                                ForEach(
                                    [
                                        Finish.oakBoards, .darkBoards, .parquet, .squareTile, .terrazzo, .concrete,
                                        .graphite,
                                    ], id: \.name
                                ) { f in
                                    Text(f.name).tag(f.name)
                                }
                            }
                        }
                        Toggle("Add three finish options", isOn: $options)
                        Toggle("Embed reference for 2D tracing", isOn: $keepReference)
                        Toggle("Open in Walkthrough", isOn: $walkAfter)
                        Separator()
                        ForEach(drawing.notices, id: \.self) { note in
                            Text(note).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                                .foregroundStyle(Ink.hint)
                        }
                        Text(
                            "Wall joints may overlap. Only approved gaps become doors. Confirm window positions and opening sizes separately."
                        )
                        .font(.system(size: 11)).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
                    }.padding(15)
                }.frame(width: 262)
            }.frame(height: 465).disabled(loading || studio.busy)
            EditorActions(
                studio: studio, primary: walkAfter ? "Build & walk" : "Build 3D model", enabled: valid,
                progress: loading
            ) {
                do {
                    let project = try drawing.model(
                        from: chosen, scale: scale, height: height, thickness: thickness, slab: slab,
                        floorFinish: floorFinish, options: options, keepReference: keepReference, doors: approved,
                        openingHeight: doorHeight)
                    studio.buildPlan(project, walkAfter: walkAfter)
                } catch { studio.problem = error.localizedDescription }
            }
        }.frame(width: 940).onAppear { reset() }
            .task(id: DoorRequest(lines: chosen, scale: scale)) {
                let lines = chosen
                let k = scale
                availableDoors = []
                approved.removeAll()
                guard k > 0 && !lines.isEmpty else { return }
                let task = Task.detached(priority: .userInitiated) { DoorGap.suggestions(lines, scale: k) }
                let doors = await withTaskCancellationHandler(
                    operation: { await task.value }, onCancel: { task.cancel() })
                if !Task.isCancelled { availableDoors = doors }
            }
    }
    private var hint: String {
        switch tool {
        case .remove: "Click a line to toggle it. Blue lines will be built."
        case .draw: points.isEmpty ? "Click the wall start." : "Click the wall end."
        case .calibrate: "Pick two endpoints of a known dimension."
        }
    }
    private func reset() {
        layer = drawing.preferredLayer
        manual = []
        selected = Set(candidates.map(\.id))
        scale = drawing.mmPerUnit ?? 0
        points = []
        tool = scale > 0 ? .remove : .calibrate
    }
    private func load(_ page: Int) {
        guard let url = drawing.sourceURL else { return }
        loading = true
        Task {
            defer { loading = false }
            do {
                var next = try await Task.detached { try PlanDrawing.read(url: url, page: page) }.value
                next.sourceURL = url
                drawing = next
                reset()
            } catch { studio.problem = error.localizedDescription }
        }
    }
    private func factor(_ size: CGSize) -> Double {
        let w = drawing.span.x
        let h = drawing.span.y
        return min((size.width - 38) / max(1e-12, w), (size.height - 38) / max(1e-12, h))
    }
    private func screen(_ p: Point2, _ size: CGSize) -> CGPoint {
        let q = (p - (drawing.minimum + drawing.maximum) * 0.5) * factor(size)
        return CGPoint(x: size.width / 2 + q.x, y: size.height / 2 - q.y)
    }
    private func click(_ point: CGPoint, _ size: CGSize) {
        let k = factor(size)
        guard k > 0 else { return }
        let p =
            Point2(point.x - size.width / 2, size.height / 2 - point.y) / k + (drawing.minimum + drawing.maximum) * 0.5
        switch tool {
        case .remove:
            var closest: UUID?
            var radius = 10 / k
            for line in candidates {
                let v = line.b - line.a
                let u = max(0, min(1, simd_dot(v, p - line.a) / simd_length_squared(v)))
                let d = simd_distance(p, line.a + v * u)
                if d < radius {
                    radius = d
                    closest = line.id
                }
            }
            if let id = closest { if selected.contains(id) { selected.remove(id) } else { selected.insert(id) } }
        case .draw:
            if let a = points.first {
                var b = p
                if orthogonal {
                    if abs(a.x - p.x) > abs(a.y - p.y) { b.y = a.y } else { b.x = a.x }
                }
                if simd_distance(a, b) * k >= 2 {
                    let s = PlanSegment(a: a, b: b)
                    manual.append(s)
                    selected.insert(s.id)
                }
                points = []
            } else {
                points = [p]
            }
        case .calibrate:
            if points.count >= 2 { points = [] }
            points.append(p)
        }
    }
    private func preview(_ ctx: inout GraphicsContext, _ size: CGSize) {
        if let image = drawing.image {
            let start = screen(Point2(drawing.minimum.x, drawing.maximum.y), size)
            let rect = CGRect(
                origin: start, size: CGSize(width: drawing.span.x * factor(size), height: drawing.span.y * factor(size))
            )
            ctx.draw(Image(decorative: image, scale: 1), in: rect)
        }
        var accepted = Path()
        var rejected = Path()
        for line in candidates {
            let a = screen(line.a, size)
            let b = screen(line.b, size)
            if selected.contains(line.id) {
                accepted.move(to: a)
                accepted.addLine(to: b)
            } else {
                rejected.move(to: a)
                rejected.addLine(to: b)
            }
        }
        ctx.stroke(rejected, with: .color(.gray.opacity(0.6)), style: StrokeStyle(lineWidth: 1.4, dash: [4, 3]))
        let width = scale > 0 ? min(14, max(3, thickness * factor(size) / scale)) : 3
        ctx.stroke(accepted, with: .color(Ink.active.opacity(0.24)), lineWidth: width)
        ctx.stroke(accepted, with: .color(Ink.active), lineWidth: 1.8)
        for (i, gap) in availableDoors.enumerated() where reviewing || approved.contains(gap.id) {
            let a = screen(gap.a, size)
            let b = screen(gap.b, size)
            let color = approved.contains(gap.id) ? Color(red: 0.016, green: 0.48, blue: 0.33) : Color.orange
            var line = Path()
            line.move(to: a)
            line.addLine(to: b)
            ctx.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 3, dash: [5, 2]))
            let pt = CGPoint(
                x: (a.x + b.x) / 2 + (gap.axis == 0 ? 0 : 12), y: (a.y + b.y) / 2 - (gap.axis == 0 ? 11 : 0))
            ctx.draw(Text("D\(i+1)").font(.system(size: 11, weight: .bold)).foregroundColor(color), at: pt)
        }
        let guides = points.map { screen($0, size) }
        var reference = Path()
        reference.addLines(guides)
        ctx.stroke(reference, with: .color(.orange), lineWidth: 2)
        for p in guides {
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(.orange))
        }
    }
}
