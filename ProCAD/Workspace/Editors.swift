import SwiftUI
import UniformTypeIdentifiers

struct InvalidNumber: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let invalid = nextValue()
        value = value || invalid
    }
}
private struct InvalidInput: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var invalidNumber: Bool {
        get { self[InvalidInput.self] }
        set { self[InvalidInput.self] = newValue }
    }
}
struct EditorSheet: View {
    @State private var invalid = false
    @ObservedObject var studio: Studio
    let editor: Editor
    var body: some View {
        VStack(spacing: 0) {
            switch editor {
            case .sketch(let feature): SketchEditor(studio: studio, feature: feature)
            case .bore(let f): BoreEditor(studio: studio, stock: f)
            case .combine(let kind): CombineEditor(studio: studio, operation: kind)
            case .plan(let drawing): PlanEditor(studio: studio, drawing: drawing)
            case .material:
                if let f = studio.selected { MaterialEditor(studio: studio, id: f.id, finish: f.finish) }
            case .photo: PhotoEditor(studio: studio)
            case .group: AssemblyEditor(studio: studio)
            case .recovery: RecoveryEditor(studio: studio)
            case .export: ExchangeEditor(studio: studio)
            case .review(let tool): ReviewEditor(studio: studio, tool: tool)
            case .commands: CommandSearch(studio: studio)
            case .guide: FieldGuide(studio: studio)
            case .lookbook: LookbookEditor(studio: studio, draft: studio.project)
            case .cabinetry: CabinetEditor(studio: studio)
            case .component(let f, let array): ComponentEditor(studio: studio, part: f, array: array)
            case .openings(let wall): OpeningEditor(studio: studio, wall: wall)
            case .levels: LevelEditor(studio: studio, site: studio.project.building ?? Building())
            case .takeoff: TakeoffEditor(studio: studio, site: studio.project.building ?? Building())
            case .sheet: PlotEditor(studio: studio)
            case .tallyReport: TallyReview(studio: studio)
            case .traceBuild(let page, let item): TraceBuilder(studio: studio, page: page, item: item)
            case .site(let tool): GroundsEditor(studio: studio, tool: tool)
            case .grade(let feature): GradeEditor(studio: studio, feature: feature)
            }
            if invalid {
                Text("Correct the highlighted value or press Escape to restore it.").foregroundStyle(Ink.amber).padding(
                    .bottom, 10)
            }
            if studio.problem != nil { MessageBar(studio: studio).padding([.bottom, .horizontal], 16) }
        }
        .font(.system(size: 13)).foregroundStyle(Ink.text).background(Ink.panel)
        .preferredColorScheme(.dark).tint(Ink.blue)
        .interactiveDismissDisabled(studio.busy)
        .environment(\.invalidNumber, invalid)
        .onPreferenceChange(InvalidNumber.self) { value in invalid = value }
    }
}

struct EditorHeader: View {
    var icon: String
    var title: String
    var subtitle: String
    var body: some View {
        HStack(spacing: 11) {
            Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(Ink.blue)
                .frame(width: 38, height: 38).background(
                    Ink.active.opacity(0.17), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 17, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Ink.hint).fixedSize(
                    horizontal: false, vertical: true)
            }
            Spacer(minLength: 1)
        }.padding(18)
        Separator()
    }
}
struct EditorActions: View {
    @Environment(\.invalidNumber) private var invalid
    @ObservedObject var studio: Studio
    var primary: String
    var enabled = true
    var progress = false
    var action: () -> Void
    var body: some View {
        Separator()
        HStack(spacing: 12) {
            if studio.busy || progress { ProgressView().controlSize(.small) }
            if studio.canStop { Button("Stop", action: studio.stopEdit) }
            Spacer()
            Button("Cancel") { studio.editor = nil }
                .keyboardShortcut(.cancelAction).disabled(studio.busy || progress)
            Button(primary, action: action).buttonStyle(.borderedProminent).tint(Ink.active)
                .keyboardShortcut(.defaultAction).disabled(!enabled || studio.busy || progress || invalid)
        }.controlSize(.large).padding(.horizontal, 18).padding(.vertical, 13)
    }
}

private struct MaterialEditor: View {
    @ObservedObject var studio: Studio
    let id: PartID
    @State var finish: Finish
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(icon: "paintpalette", title: "Material", subtitle: "Choose a finish or mix a custom surface.")
            VStack(alignment: .leading, spacing: 16) {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 15) {
                        ForEach(Finish.sorted(for: studio.project[id]?.component?.category), id: \.name) { material in
                            Button {
                                finish = material
                            } label: {
                                VStack(spacing: 6) {
                                    FinishSample(finish: material).frame(width: 42, height: 42).clipShape(Circle())
                                        .padding(3).overlay(
                                            Circle().stroke(finish == material ? Ink.blue : .clear, lineWidth: 2))
                                    Text(material.name).font(.system(size: 11)).lineLimit(1)
                                }.frame(maxWidth: .infinity)
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(height: 248)
                Separator()
                HStack {
                    Swatch(finish: finish).frame(width: 32, height: 32)
                    TextField("Finish name", text: $finish.name)
                    ColorPicker(
                        "Color",
                        selection: Binding(
                            get: { finish.swatch },
                            set: { color in
                                if let rgb = NSColor(color).usingColorSpace(.sRGB) {
                                    finish.rgb = SIMD3(
                                        Float(rgb.redComponent), Float(rgb.greenComponent), Float(rgb.blueComponent))
                                    finish.name = "Custom"
                                }
                            }), supportsOpacity: false)
                }
                Picker(
                    "Pattern",
                    selection: Binding(
                        get: { finish.pattern ?? .smooth },
                        set: {
                            finish.pattern = $0
                            finish.sampleID = nil
                        })
                ) {
                    ForEach(SurfacePattern.allCases) { item in Text(item.name).tag(item) }
                }
                if finish.sampleID != nil || (finish.pattern != nil && finish.pattern != .smooth) {
                    HStack {
                        ScalarField(title: "Repeat", value: finish.repeatMM ?? 1000) { finish.repeatMM = $0 }
                        ScalarField(title: "Grain", value: finish.grainAngle ?? 0, suffix: "°") {
                            finish.grainAngle = $0
                        }
                    }
                }
                HStack {
                    Text("Metallic").frame(width: 85, alignment: .leading)
                    Slider(value: $finish.metal, in: 0...1)
                    Text(Double(finish.metal).display(2)).monospacedDigit().frame(width: 35)
                }
                HStack {
                    Text("Roughness").frame(width: 85, alignment: .leading)
                    Slider(value: $finish.roughness, in: 0.055...1)
                    Text(Double(finish.roughness).display(2)).monospacedDigit().frame(width: 35)
                }
            }.padding(20)
            EditorActions(studio: studio, primary: "Apply finish", enabled: !finish.name.isEmpty) {
                studio.appearance(id, label: "Change material", dismiss: true) { $0.finish = finish }
            }
        }.frame(width: 465)
    }
}
private struct AssemblyEditor: View {
    @ObservedObject var studio: Studio
    @State private var name = "New assembly"
    @State private var members = Set<PartID>()
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "folder.badge.plus", title: "New assembly",
                subtitle: "Choose bodies to group in the model browser.")
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).padding(16)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(studio.project.features) { f in
                        Toggle(
                            f.name,
                            isOn: Binding(
                                get: { members.contains(f.id) },
                                set: { enabled in
                                    if enabled { members.insert(f.id) } else { members.remove(f.id) }
                                }))
                    }
                }.padding(.horizontal, 18).padding(.bottom, 16)
            }.frame(maxHeight: 250)
            EditorActions(studio: studio, primary: "Create assembly", enabled: !name.isEmpty) {
                var value = studio.project
                let group = Assembly(name: name)
                value.groups.append(group)
                for i in value.features.indices where members.contains(value.features[i].id) {
                    value.features[i].group = group.id
                }
                studio.restyle(value, label: "Create assembly", dismiss: true)
            }
        }.frame(width: 390).onAppear { if let f = studio.selected { members.insert(f.id) } }
    }
}
private struct CombineEditor: View {
    @ObservedObject var studio: Studio
    @State var operation: Operation
    @State private var left: PartID = 0
    @State private var right: PartID = 0
    private var possible: [Feature] {
        studio.project.features.filter {
            guard let body = studio.scene?.body($0.id) else { return false }
            return body.orthogonal == 1 || body.rotational == 1
        }
    }
    private func choose(_ label: String, _ part: Binding<PartID>) -> some View {
        Picker(label, selection: part) {
            Text("Select body").tag(PartID(0))
            ForEach(possible) { f in Text(f.name).tag(f.id) }
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "square.on.square", title: "Combine solids",
                subtitle:
                    "Use orthogonal solids or coaxial stepped revolutions. A solid vertical cylinder can cut or intersect a rectangular block."
            )
            VStack(alignment: .leading, spacing: 14) {
                Picker("Operation", selection: $operation) {
                    ForEach([Operation.union, .cut, .intersect]) { op in Text(op.title).tag(op) }
                }.pickerStyle(.segmented).labelsHidden()
                if possible.count >= 2 {
                    choose("Target", $left)
                    choose("Tool", $right)
                    Text(
                        operation == .cut
                            ? "Material inside the tool is removed from the target."
                            : "Both inputs remain editable in feature history."
                    )
                    .font(.callout).foregroundStyle(Ink.hint)
                } else {
                    Text("Add two compatible bodies to enable this operation.").foregroundStyle(Ink.amber)
                }
            }.padding(20)
            EditorActions(studio: studio, primary: operation.title, enabled: left != 0 && right != 0 && left != right) {
                studio.combine(operation, left, right)
            }
        }.frame(width: 420).onAppear {
            let valid = possible
            left = valid.first(where: { $0.id == studio.selection?.id })?.id ?? valid.first?.id ?? 0
            right = valid.first(where: { $0.id != left })?.id ?? 0
        }
    }
}

private struct RecoveryEditor: View {
    @ObservedObject var studio: Studio
    @State private var files: [URL] = []
    @State private var selected: URL?
    @State private var working = false
    @State private var confirming = false
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "clock.arrow.circlepath", title: "Recover a model",
                subtitle: "Open a validated checkpoint as a separate unsaved document.")
            if files.isEmpty {
                Text("No recovery copies available.").foregroundStyle(Ink.hint).padding(30)
            } else {
                List(files, id: \.self, selection: $selected) { url in
                    Text(
                        url.modificationTime.formatted(date: .abbreviated, time: .standard) + "  ·  "
                            + url.lastPathComponent.prefix(8))
                }.frame(height: 175)
                Button("Discard selected recovery copy…", role: .destructive) { confirming = true }
                    .disabled(selected == nil || working).padding(.bottom, 12)
                    .confirmationDialog("Permanently remove this recovery copy?", isPresented: $confirming) {
                        Button("Discard copy", role: .destructive) {
                            guard let file = selected,
                                let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent)
                            else { return }
                            do {
                                try Recovery.shared.discard(id)
                                files.removeAll { $0 == file }
                                selected = files.first
                            } catch { studio.problem = error.localizedDescription }
                        }
                        Button("Keep", role: .cancel) {}
                    }
            }
            EditorActions(studio: studio, primary: "Recover", enabled: selected != nil, progress: working) {
                guard let url = selected else { return }
                working = true
                Task {
                    defer { working = false }
                    do {
                        let revision = try await Task.detached {
                            let project = try Folio.decode(Folio.read(url))
                            return Revision(project: project, scene: try KernelScene.evaluate(project))
                        }.value
                        studio.editor = nil
                        ProDocument.present(revision.project, scene: revision.scene, edited: true)
                    } catch { studio.problem = error.localizedDescription }
                }
            }
        }.frame(width: 440).onAppear {
            do {
                let active = Set(
                    NSDocumentController.shared.documents.compactMap { ($0 as? ProDocument)?.studio?.recoveryID })
                files = try Recovery.shared.list().filter { url in
                    guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { return false }
                    return !active.contains(id)
                }
                selected = files.first
            } catch { studio.problem = error.localizedDescription }
        }
    }
}

private struct BoreEditor: View {
    @ObservedObject var studio: Studio
    let stock: Feature
    @State private var diameter = 10.0
    @State private var offset = Point2.zero
    @State private var through = true
    @State private var depth = 5.0
    private var size: Point3 {
        guard let b = studio.scene?.body(stock.id) else { return .zero }
        return b.maxPoint.value - b.minPoint.value
    }
    private var valid: Bool {
        diameter > 0 && abs(offset.x) + diameter / 2 < size.x / 2 && abs(offset.y) + diameter / 2 < size.y / 2
            && (through || (depth > 0 && depth < size.z))
    }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "circle.dashed", title: "Circular bore",
                subtitle: "Offsets use world X and Y from the block center. Blind depth starts at the top face.")
            HStack(spacing: 18) {
                Canvas { ctx, s in
                    let t = PlanTransform(
                        points: [Point2(-size.x / 2, -size.y / 2), Point2(size.x / 2, size.y / 2)], size: s, inset: 22)
                    let outline = CGRect(
                        origin: t.screen(Point2(-size.x / 2, size.y / 2)),
                        size: CGSize(width: size.x * t.scale, height: size.y * t.scale))
                    ctx.fill(Path(outline), with: .color(Ink.blue.opacity(0.22)))
                    ctx.stroke(Path(outline), with: .color(Ink.blue), lineWidth: 1)
                    let center = t.screen(offset)
                    let r = diameter * t.scale * 0.5
                    let hole = Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2))
                    ctx.fill(hole, with: .color(Ink.canvas))
                    ctx.stroke(hole, with: .color(valid ? Ink.amber : .red), lineWidth: 1.5)
                }.frame(width: 254, height: 192).background(Ink.canvas).clipped()
                VStack(spacing: 10) {
                    ScalarField(title: "Diameter", value: diameter) { diameter = $0 }
                    ScalarField(title: "Offset X", value: offset.x) { offset.x = $0 }
                    ScalarField(title: "Offset Y", value: offset.y) { offset.y = $0 }
                    Toggle("Through", isOn: $through)
                    if !through { ScalarField(title: "Depth", value: depth) { depth = $0 } }
                }.frame(width: 213)
            }.padding(18)
            EditorActions(studio: studio, primary: "Cut bore", enabled: valid) {
                guard let b = studio.scene?.body(stock.id) else { return }
                let start = through ? b.minPoint.z - 1 : b.maxPoint.z - depth
                let radius = diameter / 2
                var proposal = studio.project
                let cylinder = Feature(
                    name: "Bore tool", operation: .cylinder, size: Point3(radius, radius, b.maxPoint.z - start + 1),
                    origin: Point3(b.origin.x + offset.x, b.origin.y + offset.y, start), group: stock.group,
                    visible: false)
                let result = Feature(
                    name: "Bored " + stock.name, operation: .cut, left: stock.id, right: cylinder.id,
                    group: stock.group, finish: stock.finish)
                guard let index = proposal.features.firstIndex(where: { $0.id == stock.id }) else { return }
                proposal.features[index].visible = false
                proposal.features.append(contentsOf: [cylinder, result])
                studio.apply(proposal, label: "Circular bore", selecting: result.id, dismiss: true)
            }
        }.frame(width: 540).onAppear {
            diameter = min(size.x, size.y) * 0.25
            depth = size.z * 0.5
        }
    }
}
