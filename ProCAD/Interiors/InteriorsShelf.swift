import SwiftUI

struct InteriorsShelf: View {
    @ObservedObject var studio: Studio
    private func tool(_ name: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        ToolButton(tip: name, action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 19, weight: .medium)).foregroundStyle(Ink.blue).frame(
                    height: 24)
                Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }.frame(minWidth: 65, maxWidth: 82, minHeight: 53)
        }
    }
    private var divider: some View { Separator(vertical: true).frame(height: 36).padding(.horizontal, 5) }
    var body: some View {
        HStack(spacing: 3) {
            tool("Visualizer", "paintpalette") { studio.editor = .lookbook }.disabled(
                studio.device == nil || studio.project.features.isEmpty)
            tool("Cabinets", "cabinet") { studio.editor = .cabinetry }
            tool("Furniture", "sofa") { studio.editor = .site(.fixture) }
            divider
            tool("Counter", "rectangle.bottomhalf.filled") { studio.construction(.counter) }
            tool("Flooring", "square.grid.3x3") { studio.construction(.flooring) }
            tool("Backsplash", "rectangle.grid.3x2") { studio.construction(.backsplash) }
            tool("Crown", "square.3.layers.3d.top.filled") { studio.construction(.crown) }
            tool("Baseboard", "rectangle.bottomthird.inset.filled") { studio.construction(.baseboard) }
            divider
            tool("Material", "circle.lefthalf.filled") { studio.editor = .material }.disabled(studio.selected == nil)
            tool("Cut list", "scissors") { studio.editor = .review(.cuts) }
            tool("Review", "checklist") { studio.editor = .review(.coordination) }
            tool("Takeoff", "list.bullet.rectangle") { studio.editor = .takeoff }
            Spacer()
            Menu {
                ForEach(RenderStyle.allCases) { style in
                    Button(style.rawValue) { studio.settings.style = style }
                }
                Divider()
                Button("Presentation camera") {
                    studio.settings = .presentation(bounds: studio.bounds, aspect: studio.aspect)
                }
            } label: {
                Label(studio.settings.style.rawValue, systemImage: studio.settings.style.icon)
                    .padding(.horizontal, 9).frame(height: 30).insetWell()
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.padding(.horizontal, 12).frame(height: 68).background(Ink.bar).disabled(studio.busy)
    }
}

struct FinishSample: View {
    var finish: Finish
    private static let samples = SheetMaterials(project: Project())
    var body: some View {
        ZStack {
            finish.swatch
            if let sample = Self.samples.image(for: finish) {
                Image(decorative: sample, scale: 1).resizable().opacity(
                    finish.pattern == .woven || finish.pattern == .lap ? 0.35 : 0.71
                )
                .rotationEffect(.degrees(finish.grainAngle ?? 0))
            }
            if let pattern = finish.pattern {
                Canvas { c, size in
                    let vertical = pattern == .subway || pattern == .porcelain
                    let boards = [.oakBoards, .darkBoards, .herringbone].contains(pattern)
                    guard vertical || boards else { return }
                    var path = Path()
                    let h = size.height / (boards ? 6 : 4)
                    for j in 0..<7 {
                        let y = CGFloat(j) * h
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: size.width, y: y))
                        let pitch = pattern == .porcelain ? h : (boards ? 4 * h : 2 * h)
                        for x in stride(
                            from: (pattern != .porcelain && j % 2 == 1 ? pitch / 2 : 0), to: size.width, by: pitch)
                        {
                            path.move(to: CGPoint(x: x, y: y))
                            path.addLine(to: CGPoint(x: x, y: y + h))
                        }
                    }
                    c.stroke(path, with: .color(.black.opacity(0.28)), lineWidth: 0.75)
                }
            }
            LinearGradient(
                colors: [.white.opacity(0.19), .clear, .black.opacity(0.12)], startPoint: .topLeading,
                endPoint: .bottomTrailing)
        }.clipped()
    }
}

struct CabinetEditor: View {
    @ObservedObject var studio: Studio
    @State private var run = Casework(level: Level(name: "Level 1", elevation: 0))
    @State private var upper = false
    private var units: DrawingUnits { studio.project.units }
    private var levels: [Level] { studio.project.building?.levels ?? [run.level] }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "cabinet", title: "Cabinet run",
                subtitle:
                    "Lay out a bank of panel assemblies. Each generated board and pull remains individually editable.")
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 11) {
                    Picker("Type", selection: $upper) {
                        Text("Base").tag(false)
                        Text("Upper").tag(true)
                    }.pickerStyle(.segmented)
                        .onChange(of: upper) { _, up in
                            run.depth = up ? 360 : 610
                            run.height = up ? 900 : 870
                            run.toe = up ? 0 : 100
                            run.worktop = up ? 0 : 30
                            run.splash = 0
                            run.cornice = up
                            run.name = up ? "Upper cabinets" : "Base cabinets"
                            run.origin.z = run.level.elevation + (up ? 1560 : 0)
                        }
                    TextField("Name", text: $run.name).textFieldStyle(.roundedBorder)
                    Picker(
                        "Level",
                        selection: Binding(
                            get: { run.level.id },
                            set: { id in
                                if let level = levels.first(where: { $0.id == id }) {
                                    run.origin.z += level.elevation - run.level.elevation
                                    run.level = level
                                }
                            })
                    ) { ForEach(levels) { level in Text(level.name).tag(level.id) } }
                    Stepper("\(run.count) bays", value: $run.count, in: 1...40)
                    LengthField("Run width", $run.width, units)
                    LengthField("Depth", $run.depth, units)
                    LengthField("Height", $run.height, units)
                    LengthField("Panel stock", $run.gauge, units)
                    if upper {
                        Toggle("Stepped crown", isOn: $run.cornice)
                    } else {
                        LengthField("Toe kick", $run.toe, units)
                        LengthField("Counter", $run.worktop, units)
                        LengthField("Overhang", $run.overhang, units)
                        LengthField("Backsplash", $run.splash, units)
                    }
                }.frame(width: 253)
                Separator(vertical: true)
                VStack(alignment: .leading, spacing: 12) {
                    Canvas { ctx, size in
                        let factor = min(
                            (size.width - 24) / max(1, run.width), (size.height - 30) / max(1, run.height + run.worktop)
                        )
                        let w = max(1, run.width * factor)
                        let h = max(1, run.height * factor)
                        let toe = max(0, run.toe * factor)
                        let x = (size.width - w) / 2
                        let y = (size.height - h) / 2
                        ctx.fill(Path(CGRect(x: x, y: y, width: w, height: h)), with: .color(Ink.bar))
                        for i in 0..<run.count {
                            let width = w / Double(run.count)
                            let r = CGRect(x: x + width * Double(i), y: y, width: width, height: max(1, h - toe))
                                .insetBy(dx: 1, dy: 1)
                            ctx.fill(Path(r), with: .color(run.cabinet.swatch))
                            if run.style == .shaker {
                                ctx.stroke(
                                    Path(r.insetBy(dx: 5, dy: 5)), with: .color(.black.opacity(0.35)), lineWidth: 1.8)
                            }
                        }
                        if run.worktop > 0 {
                            ctx.fill(
                                Path(
                                    CGRect(
                                        x: x - 3, y: y - run.worktop * factor, width: w + 6,
                                        height: run.worktop * factor)), with: .color(run.counter.swatch))
                        }
                    }.frame(height: 122).background(Ink.canvas, in: RoundedRectangle(cornerRadius: 9))
                    Readout(label: "Bay width", value: units.length(run.width / Double(run.count)))
                    Picker("Door style", selection: $run.style) {
                        ForEach(Casework.Style.allCases, id: \.self) { style in Text(style.rawValue).tag(style) }
                    }
                    Picker(
                        "Cabinets",
                        selection: Binding(
                            get: { run.cabinet.name },
                            set: { name in run.cabinet = Finish.library.first { $0.name == name } ?? .oak })
                    ) {
                        ForEach(Finish.library, id: \.name) { f in Text(f.name).tag(f.name) }
                    }
                    LengthField("Center X", $run.origin.x, units)
                    LengthField("Center Y", $run.origin.y, units)
                    LengthField("Base Z", $run.origin.z, units)
                    ScalarField(title: "Rotation", value: run.yaw, suffix: "°") { run.yaw = $0 }
                    Text("Local front faces −Y. Use the visualizer to compare surface and hardware options.").font(
                        .callout
                    ).foregroundStyle(Ink.hint)
                }.frame(width: 290)
            }.padding(20).frame(height: 486)
            EditorActions(studio: studio, primary: "Place cabinets") {
                do {
                    var value = studio.project
                    let first = value.features.count
                    try value.add(run)
                    studio.apply(
                        value, label: "Place cabinetry", selecting: value.features[first].id, fit: true, dismiss: true)
                } catch { studio.problem = error.localizedDescription }
            }
        }.frame(width: 650)
            .onAppear {
                if let first = studio.project.building?.levels.first {
                    run.level = first
                    run.origin.z = first.elevation
                }
                if studio.project.visibleCount > 0 { run.origin.x = studio.bounds.hi.x + 1500 }
            }
    }
}
