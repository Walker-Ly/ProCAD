import SwiftUI
import simd

struct SketchEditor: View {
    @ObservedObject var studio: Studio
    @State var feature: Feature
    @State private var drawing = true
    @State private var selected = 0
    @State private var moving: Int?
    @State private var snap = true
    @State private var spacing = 5.0
    @State private var center = Point2.zero
    @State private var span = 100.0
    @State private var kind = Constraint.Kind.horizontal
    @State private var second = 1
    @State private var dimension = 20.0
    @State private var working = false
    @State private var solvedMessage = ""
    @State private var prior: [Feature] = []
    private var points: [Point2] { feature.profile }
    private var turning: Bool { feature.operation == .revolve }
    private var edgeEnd: Int { (selected + 1) % max(1, points.count) }
    private var valid: Bool { points.count >= 3 && !feature.name.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "pencil.and.outline", title: turning ? "Radius–height profile" : "Sketch on XY",
                subtitle:
                    "Click to add points. Drag a vertex to move it. Select a vertex to edit the edge that follows it.")
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 6) {
                        Button(drawing ? "Close loop" : "Add points") { drawing.toggle() }.disabled(points.count < 3)
                        Button("Rectangle") { replace(with: Feature.make(.extrude).profile) }
                        Button("Clear") { replace(with: []) }.disabled(points.isEmpty)
                        Glyph(icon: "arrow.uturn.backward", tip: "Undo sketch edit") {
                            if let old = prior.popLast() {
                                feature = old
                                selected = 0
                                drawing = points.count < 3
                            }
                        }.disabled(prior.isEmpty)
                        Spacer()
                        Toggle("Snap", isOn: $snap)
                        Picker("Grid", selection: $spacing) {
                            ForEach([0.1, 1, 5, 10, 25, 100, 500], id: \.self) { n in Text(n.display() + " mm").tag(n) }
                        }.labelsHidden().frame(width: 91)
                        Glyph(icon: "minus.magnifyingglass", tip: "Zoom out") { span = min(2e9, span * 1.5) }
                        Glyph(icon: "plus.magnifyingglass", tip: "Zoom in") { span = max(0.001, span / 1.5) }
                        Glyph(icon: "scope", tip: "Fit sketch") { fit() }
                    }.padding(10)
                    Separator()
                    GeometryReader { g in
                        Canvas { context, size in draw(&context, size) }
                            .background(Ink.canvas).clipped().contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0).onChanged { drag($0, g.size) }.onEnded {
                                    finish($0, g.size)
                                })
                    }
                    Separator()
                    HStack {
                        Text("\(points.count) vertices · \(feature.constraints.count) rules")
                        Spacer()
                        Text(
                            solvedMessage.isEmpty
                                ? (drawing ? "Click the first point to close" : "Closed loop") : solvedMessage
                        )
                        .foregroundStyle(solvedMessage.isEmpty ? Ink.hint : Ink.green)
                    }.font(.system(size: 11)).padding(11).foregroundStyle(Ink.hint)
                }
                Separator(vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        TextField("Feature name", text: $feature.name).textFieldStyle(.roundedBorder)
                        Picker("Build", selection: $feature.operation) {
                            ForEach(
                                feature.component == nil ? [Operation.extrude, .revolve, .loft, .sweep] : [.extrude]
                            ) { op in Text(op.title).tag(op) }
                        }.onChange(of: feature.operation) { _, new in
                            if new == .loft && feature.parameter == 0 { feature.parameter = 0.6 }
                            if new == .sweep && feature.shift == .zero { feature.shift.x = 10 }
                        }
                        if turning {
                            Text("X is radius, Y is height. Stay to the right of the vertical axis.").foregroundStyle(
                                Ink.hint
                            ).font(.callout)
                        } else {
                            ScalarField(title: "Height", value: feature.size.z) { feature.size.z = $0 }
                        }
                        if feature.operation == .loft {
                            ScalarField(title: "Top scale", value: feature.parameter, suffix: "×") {
                                feature.parameter = $0
                            }
                        }
                        if [.loft, .sweep].contains(feature.operation) {
                            Text(feature.operation == .loft ? "Top displacement" : "Midpoint displacement").font(
                                .callout)
                            ScalarField(title: "Shift X", value: feature.shift.x) { feature.shift.x = $0 }
                            ScalarField(title: "Shift Y", value: feature.shift.y) { feature.shift.y = $0 }
                        }
                        if points.indices.contains(selected) {
                            Separator()
                            SectionTag("Vertex P\(selected+1)")
                            ScalarField(title: turning ? "Radius" : "X", value: points[selected].x) {
                                setCoordinate($0, axis: 0)
                            }
                            ScalarField(title: turning ? "Height" : "Y", value: points[selected].y) {
                                setCoordinate($0, axis: 1)
                            }
                            if feature.constraints.isEmpty {
                                Button("Remove point") {
                                    remember()
                                    feature.profile.remove(at: selected)
                                    selected = 0
                                    if points.count < 3 { drawing = true }
                                }
                            }
                        }
                        if points.count >= 3 && points.indices.contains(selected) {
                            Separator()
                            SectionTag("Edge E\(selected+1)")
                            Readout(
                                label: "Length",
                                value: simd_distance(points[selected], points[edgeEnd]).display(5) + " mm")
                            Picker("Rule", selection: $kind) {
                                ForEach(Constraint.Kind.allCases, id: \.self) { rule in Text(rule.label).tag(rule) }
                            }
                            if kind.secondEdge {
                                Picker("Other", selection: $second) {
                                    ForEach(points.indices, id: \.self) { i in Text("E\(i+1)").tag(i) }
                                }
                            }
                            if kind.dimension { ScalarField(title: "Value", value: dimension) { dimension = $0 } }
                            HStack {
                                Button("Add rule", action: addRule).disabled(
                                    points.count > 128 || (kind.secondEdge && second == selected))
                                Button("Solve", action: solve).disabled(!valid || working)
                            }
                            ForEach(feature.constraints.indices, id: \.self) { i in
                                let rule = feature.constraints[i]
                                HStack {
                                    Text(rule.label + (rule.kind.dimension ? "  " + rule.value.display() : "")).font(
                                        .system(size: 11))
                                    Spacer()
                                    Glyph(icon: "xmark", tip: "Remove rule", size: 19) {
                                        remember()
                                        feature.constraints.remove(at: i)
                                    }
                                }
                            }
                        }
                    }.padding(15)
                }.frame(width: 252)
            }.frame(height: 456).disabled(working || studio.busy)
            EditorActions(
                studio: studio, primary: studio.project[feature.id] == nil ? "Create solid" : "Apply sketch",
                enabled: valid, progress: working
            ) {
                studio.edit(feature, label: "Edit sketch", dismiss: true)
            }
        }.frame(width: 908)
            .onAppear {
                drawing = points.count < 3
                fit()
            }
            .onChange(of: feature) { _, _ in studio.problem = nil }
    }
    private func remember() {
        if prior.count >= 40 { prior.removeFirst() }
        prior.append(feature)
        solvedMessage = ""
    }
    private func replace(with p: [Point2]) {
        remember()
        feature.profile = p
        feature.constraints = []
        selected = 0
        second = 1
        drawing = p.isEmpty
        fit()
    }
    private func fit() {
        guard let first = points.first else {
            span = 100
            center = .zero
            return
        }
        let lo = points.reduce(first, simd_min)
        let hi = points.reduce(first, simd_max)
        center = (hi + lo) * 0.5
        span = max(1, max(hi.x - lo.x, hi.y - lo.y) * 1.55)
    }
    private func setCoordinate(_ n: Double, axis: Int) {
        guard points.indices.contains(selected), abs(n) <= 1e9 else { return }
        remember()
        feature.profile[selected][axis] = n
    }
    private func addRule() {
        guard points.count >= 3 else { return }
        remember()
        drawing = false
        let c = min(second, points.count - 1)
        feature.constraints.append(
            Constraint(kind: kind, a: selected, b: edgeEnd, c: c, d: (c + 1) % points.count, value: dimension))
    }
    private func solve() {
        working = true
        let copy = feature
        Task {
            defer { working = false }
            do {
                let s = try await Task.detached {
                    try KernelScene.evaluate(
                        Project(groups: copy.group.map { [Assembly(id: $0, name: "Sketch")] } ?? [], features: [copy]))
                }.value
                remember()
                feature.profile = s.solved(copy.id)
                solvedMessage = "Solved · max error \((s.body(copy.id)?.residual ?? 0).display(9)) mm"
                fit()
            } catch { studio.problem = error.localizedDescription }
        }
    }
    private func screen(_ p: Point2, _ size: CGSize) -> CGPoint {
        let v = (p - center) * (size.height / span)
        return CGPoint(x: size.width / 2 + v.x, y: size.height / 2 - v.y)
    }
    private func world(_ p: CGPoint, _ size: CGSize) -> Point2 {
        let q = center + Point2(p.x - size.width / 2, size.height / 2 - p.y) * (span / size.height)
        return snap ? (q / spacing).rounded(.toNearestOrAwayFromZero) * spacing : q
    }
    private func nearest(_ p: CGPoint, _ size: CGSize) -> Int? {
        points.indices.first {
            let v = screen(points[$0], size)
            return hypot(v.x - p.x, v.y - p.y) < 9
        }
    }
    private func drag(_ g: DragGesture.Value, _ size: CGSize) {
        guard hypot(g.translation.width, g.translation.height) > 2 else { return }
        if moving == nil, let i = nearest(g.startLocation, size) {
            moving = i
            selected = i
            remember()
        }
        if let i = moving { feature.profile[i] = world(g.location, size) }
    }
    private func finish(_ g: DragGesture.Value, _ size: CGSize) {
        defer { moving = nil }
        if moving != nil { return }
        if let i = nearest(g.location, size) {
            selected = i
            if i == 0 && points.count >= 3 { drawing = false }
        } else if drawing && points.count < 2048 {
            remember()
            feature.profile.append(world(g.location, size))
            selected = points.count - 1
        }
    }
    private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
        let zero = screen(.zero, size)
        var grid = Path()
        var pitch = spacing * size.height / span
        while pitch > 0 && pitch < 10 { pitch *= 5 }
        if pitch > 0 {
            for x in stride(from: zero.x.truncatingRemainder(dividingBy: pitch), to: size.width, by: pitch) {
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            for y in stride(from: zero.y.truncatingRemainder(dividingBy: pitch), to: size.height, by: pitch) {
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
        }
        ctx.stroke(grid, with: .color(Ink.stroke), lineWidth: 0.7)
        func segment(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ width: Double) {
            var path = Path()
            path.move(to: a)
            path.addLine(to: b)
            ctx.stroke(path, with: .color(color), lineWidth: width)
        }
        segment(CGPoint(x: zero.x, y: 0), CGPoint(x: zero.x, y: size.height), Ink.green.opacity(0.7), 1)
        segment(CGPoint(x: 0, y: zero.y), CGPoint(x: size.width, y: zero.y), .red.opacity(0.6), 1)
        let locations = points.map { screen($0, size) }
        var outline = Path()
        outline.addLines(locations)
        if locations.count >= 3 {
            outline.closeSubpath()
            ctx.fill(outline, with: .color(Ink.blue.opacity(0.10)))
        }
        ctx.stroke(outline, with: .color(Ink.blue), lineWidth: 1.7)
        if locations.count >= 3, locations.indices.contains(selected) {
            segment(locations[selected], locations[edgeEnd], Ink.amber, 2.4)
        }
        for (i, p) in locations.enumerated() {
            ctx.fill(
                Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)),
                with: .color(i == selected ? Ink.amber : Ink.text))
            if locations.count <= 50 {
                ctx.draw(
                    Text("P\(i+1)").font(.system(size: 11, weight: .medium)).foregroundColor(Ink.text),
                    at: CGPoint(x: p.x + 10, y: p.y - 13))
            }
        }
    }
}
