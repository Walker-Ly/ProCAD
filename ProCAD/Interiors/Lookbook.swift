import Metal
import SwiftUI
import UniformTypeIdentifiers

struct LookbookEditor: View {
    enum Viewpoint: String, CaseIterable {
        case presentation = "Presentation"
        case current = "Viewport"
        case iso = "Isometric"
        case plan = "Top"
        case front = "Front"
    }
    @ObservedObject var studio: Studio
    @State var draft: Project
    @State private var surface: Category?
    @State private var group: PartID?
    @State private var reference: UUID?
    @State private var alternative: UUID?
    @State private var name = ""
    @State private var comparison = true
    @State private var fraction = 0.48
    @State private var viewpoint = Viewpoint.presentation
    @State private var images: [CGImage] = []
    @State private var revision = 0
    @State private var working = false
    @State private var rendering = false
    @State private var scale = 1.0
    @State private var angle = 0.0
    @State private var renderer = PresentationRenderer()
    @State private var radiance = Radiance()
    @State private var costs = false
    @State private var includePrice = true
    @State private var traced = true
    @State private var saving: Task<Void, Never>?
    @State private var exportProgress = 0.0
    private var estimate: FinishComparison? {
        studio.scene.map { FinishComparison(a: original, b: draft, scene: $0) }
    }
    private var options: [Look] { draft.looks ?? [] }
    private var categories: [Category] {
        let found = Set(draft.features.compactMap { $0.component?.category })
        return Category.allCases.filter(found.contains)
    }
    private var original: Project {
        var base = studio.project
        base.samples = draft.samples
        return options.first(where: { $0.id == reference })?.apply(to: base) ?? base
    }
    private var labelA: String { options.first(where: { $0.id == reference })?.name ?? "Original" }
    private var labelB: String {
        options.first(where: { $0.id == alternative })?.name ?? (name.isEmpty ? "Working option" : name)
    }
    private var targets: [Int] {
        draft.finishTargets(
            draft.features.indices.filter { i in
                let f = draft.features[i]
                if surface == nil && group == nil { return f.id == studio.selection?.id }
                return (surface == nil || f.component?.category == surface) && (group == nil || f.group == group)
            })
    }
    private var current: Finish? { targets.first.map { draft.features[$0].finish } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "paintpalette.fill").foregroundStyle(Ink.blue).font(.system(size: 17))
                Text("Atelier").font(.system(size: 17, weight: .semibold))
                if let quote = estimate, !quote.lines.isEmpty {
                    CostBadge(comparison: quote) { costs = true }.frame(width: 251)
                }
                Spacer()
                Toggle("Ray trace", isOn: $traced).toggleStyle(.switch).controlSize(.small)
                    .disabled(studio.device?.gpu.supportsRaytracing != true)
                    .onChange(of: traced) { _, _ in requestRender() }
                if rendering { ProgressView().controlSize(.mini) }
                Toggle("Compare", isOn: $comparison).toggleStyle(.switch).controlSize(.small)
                Picker("Camera", selection: $viewpoint) {
                    ForEach(Viewpoint.allCases, id: \.self) { v in Text(v.rawValue).tag(v) }
                }.labelsHidden().frame(width: 138)
            }.padding(.horizontal, 20).frame(height: 57)
            Separator()
            HStack(spacing: 0) {
                VStack(spacing: 13) {
                    HStack(spacing: 16) {
                        Picker("A", selection: $reference) {
                            Text("Original").tag(UUID?.none)
                            ForEach(options) { o in Text(o.name).tag(Optional(o.id)) }
                        }.disabled(!comparison)
                        Picker("B", selection: $alternative) {
                            Text("Working option").tag(UUID?.none)
                            ForEach(options) { o in Text(o.name).tag(Optional(o.id)) }
                        }.onChange(of: alternative) { _, id in
                            if let option = options.first(where: { $0.id == id }) {
                                draft = option.apply(to: draft)
                                requestRender()
                            }
                        }
                    }
                    preview
                    HStack {
                        TextField("Name this option", text: $name).textFieldStyle(.roundedBorder)
                        Button("Save option") {
                            do {
                                try draft.capture(name)
                                alternative = draft.looks?.last?.id
                                name = ""
                            } catch { studio.problem = error.localizedDescription }
                        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if let quote = estimate, !quote.lines.isEmpty {
                            Toggle("Show costs", isOn: $includePrice).help(
                                "Include both priced subtotals and the difference on the comparison image")
                        }
                        Menu("Export A/B") {
                            Button("Comparison PNG…") { export(pdf: false) }
                            Button("Client review PDF…") { export(pdf: true) }
                        }.fixedSize().disabled(images.count != 2)
                    }
                }.padding(15).frame(width: 692)
                Separator(vertical: true)
                palette
            }.frame(height: 536).disabled(working)
            if let saving {
                HStack {
                    ProgressView(value: exportProgress).frame(width: 190)
                    Text("Rendering A/B · \(Int(exportProgress*100))%")
                    Button("Stop") { saving.cancel() }
                }.padding(.bottom, 6)
            }
            EditorActions(studio: studio, primary: "Apply & keep options", progress: working) {
                studio.restyle(draft, label: "Apply finish option", dismiss: true)
            }
        }.frame(width: 1000)
            .sheet(isPresented: $costs) {
                if let scene = studio.scene {
                    FinishQuoteView(a: original, b: draft, scene: scene, labels: (labelA, labelB)) {
                        draft.finishBook = $0
                    }
                }
            }
            .onDisappear { saving?.cancel() }
            .onAppear {
                traced = studio.device?.gpu.supportsRaytracing == true
                surface = categories.contains(.counter) ? .counter : categories.first
                if surface == nil && studio.selected == nil { group = draft.groups.first?.id }
                if let first = options.first { reference = first.id }
                if options.count > 1 { alternative = options[1].id } else { comparison = false }
                requestRender()
            }
            .onChange(of: reference) { _, _ in requestRender() }
            .onChange(of: viewpoint) { _, _ in
                scale = 1
                angle = 0
                requestRender()
            }
            .task(id: revision) { await render() }
    }

    private var preview: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                Ink.canvas
                if images.count == 2 {
                    Image(decorative: images[1], scale: 1).resizable().frame(width: size.width, height: size.height)
                    if comparison {
                        Image(decorative: images[0], scale: 1).resizable().frame(width: size.width, height: size.height)
                            .mask(alignment: .leading) { Rectangle().frame(width: fraction * size.width) }
                        Rectangle().fill(.white.opacity(0.92)).frame(width: 2).offset(x: size.width * fraction - 1)
                        Image(systemName: "arrow.left.and.right").font(.system(size: 12, weight: .bold))
                            .frame(width: 32, height: 32).background(Ink.active, in: Circle()).shadow(radius: 5)
                            .position(x: size.width * fraction, y: size.height / 2)
                    }
                    HStack {
                        if comparison { badge("A  ·  " + labelA) }
                        Spacer()
                        badge("B  ·  " + labelB)
                    }.padding(11).allowsHitTesting(false)
                    VStack {
                        Spacer()
                        HStack {
                            Glyph(icon: "arrow.turn.up.left", tip: "Rotate left") {
                                angle -= 0.22
                                requestRender()
                            }
                            Glyph(icon: "arrow.turn.up.right", tip: "Rotate right") {
                                angle += 0.22
                                requestRender()
                            }
                            Glyph(icon: "minus.magnifyingglass", tip: "Zoom out") {
                                scale = min(4, scale * 1.16)
                                requestRender()
                            }
                            Glyph(icon: "plus.magnifyingglass", tip: "Zoom in") {
                                scale = max(0.22, scale / 1.16)
                                requestRender()
                            }
                            Glyph(icon: "scope", tip: "Reset camera") {
                                scale = 1
                                angle = 0
                                requestRender()
                            }
                        }.padding(4).floating()
                    }.frame(maxWidth: .infinity).padding(.bottom, 11)
                } else {
                    ProgressView().frame(width: size.width, height: size.height)
                }
            }
            .contentShape(Rectangle()).simultaneousGesture(
                DragGesture(minimumDistance: 3).onChanged { g in
                    if comparison { fraction = min(0.98, max(0.02, g.location.x / size.width)) }
                }
            ).clipShape(RoundedRectangle(cornerRadius: 9))
        }.frame(height: 414)
    }
    private func badge(_ text: String) -> some View {
        Text(text).font(.system(size: 11, weight: .semibold)).lineLimit(1).padding(.horizontal, 10).padding(
            .vertical, 6
        ).floating()
    }
    private var palette: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTag("Apply to option B")
                Spacer()
                Button("Add photo…", action: addSample).controlSize(.small)
            }
            Picker("Surface", selection: $surface) {
                Text(group == nil ? "Selected body" : "All in assembly").tag(Category?.none)
                ForEach(categories) { c in Text(c.rawValue).tag(Optional(c)) }
            }
            Picker("Scope", selection: $group) {
                Text("All assemblies").tag(PartID?.none)
                ForEach(draft.groups) { g in Text(g.name).tag(Optional(g.id)) }
            }
            let ids = targets
            HStack {
                Text(ids.isEmpty ? "No matching parts" : "\(ids.count) parts").foregroundStyle(
                    ids.isEmpty ? Ink.amber : Ink.hint)
                Spacer()
                if let i = ids.first {
                    Button(draft.features[i].visible ? "Hide" : "Show") {
                        let visible = !draft.features[i].visible
                        for id in ids { draft.features[id].visible = visible }
                        alternative = nil
                        requestRender()
                    }
                }
            }.font(.system(size: 11))
            Separator()
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 12) {
                    ForEach(draft.samples ?? []) { sample in
                        Button {
                            for i in ids { draft.features[i].finish = sample.finish() }
                            alternative = nil
                            requestRender()
                        } label: {
                            VStack(spacing: 4) {
                                if let image = NSImage(data: sample.data) {
                                    Image(nsImage: image).resizable().scaledToFill().frame(height: 47)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6).stroke(
                                                current?.sampleID == sample.id ? Ink.blue : Ink.stroke, lineWidth: 2))
                                }
                                Text(sample.name).font(.system(size: 10)).lineLimit(1)
                            }
                        }.buttonStyle(.plain).disabled(ids.isEmpty)
                    }
                    ForEach(Finish.sorted(for: surface), id: \.name) { f in
                        Button {
                            for i in ids { draft.features[i].finish = f }
                            alternative = nil
                            requestRender()
                        } label: {
                            VStack(spacing: 4) {
                                FinishSample(finish: f).frame(height: 47).clipShape(RoundedRectangle(cornerRadius: 6))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6).stroke(
                                            current == f ? Ink.blue : Ink.stroke, lineWidth: current == f ? 2 : 1))
                                Text(f.name).font(.system(size: 10)).lineLimit(1).minimumScaleFactor(0.85)
                            }
                        }.buttonStyle(.plain).disabled(ids.isEmpty)
                    }
                }.padding(.trailing, 5)
            }
            if let finish = current, finish.sampleID != nil || (finish.pattern ?? .smooth) != .smooth {
                ScalarField(title: "Repeat", value: finish.repeatMM ?? 1000) { v in
                    guard (1...100000).contains(v) else {
                        studio.problem = "Repeat must be 1–100,000 mm."
                        return
                    }
                    for i in ids { draft.features[i].finish.repeatMM = v }
                    alternative = nil
                    requestRender()
                }
                ScalarField(title: "Grain", value: finish.grainAngle ?? 0, suffix: "°") { v in
                    for i in ids { draft.features[i].finish.grainAngle = v.truncatingRemainder(dividingBy: 360) }
                    alternative = nil
                    requestRender()
                }
            }
            Text("Screen colors and grain are illustrative. Confirm the physical sample before ordering.")
                .font(.system(size: 11)).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
        }.padding(15)
    }
    private func requestRender() { revision += 1 }
    private func pair(_ scene: KernelScene) -> (RenderInput, RenderInput) {
        var settings = studio.settings
        if viewpoint == .presentation {
            settings = .presentation(bounds: studio.bounds, aspect: 1.6)
        } else if viewpoint != .current {
            settings.camera.look(viewpoint == .iso ? .iso : (viewpoint == .plan ? .top : .front))
            settings.camera.fit(studio.bounds, aspect: 1.6)
        } else {
            settings.camera.span *= max(1, studio.aspect / 1.6)
        }
        settings.camera.span *= scale
        settings.camera.azimuth += angle
        settings.grid = false
        settings.style = .photograph
        return (
            RenderInput(scene: scene, project: original, settings: settings),
            RenderInput(scene: scene, project: draft, settings: settings)
        )
    }
    private func render() async {
        guard let scene = studio.scene, let device = studio.device else { return }
        rendering = true
        defer { if !Task.isCancelled { rendering = false } }
        do {
            try await Task.sleep(for: .milliseconds(65))
            let (a, b) = pair(scene)
            let first = try await renderer.photo(a, device: device)
            let second = try await renderer.photo(b, device: device)
            try Task.checkCancellation()
            images = [first, second]
            if traced && a.settings.section == nil {
                try await Task.sleep(for: .milliseconds(260))
                let highA = try await radiance.photo(a, device: device, width: 1024, height: 640, samples: 18)
                let highB = try await radiance.photo(b, device: device, width: 1024, height: 640, samples: 18)
                try Task.checkCancellation()
                images = [highA, highB]
            }
        } catch is CancellationError { return } catch { studio.problem = error.localizedDescription }
    }
    private func addSample() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .tiff, .heic]
        panel.message = "Choose a flat, evenly lit finish sample. A reduced copy is embedded in the model."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let swatch = try await Task.detached(priority: .userInitiated) {
                    try SurfaceSample.make(
                        Folio.read(url, limit: 32 * 1024 * 1024), name: url.deletingPathExtension().lastPathComponent)
                }.value
                var next = draft
                next.samples = (draft.samples ?? []) + [swatch]
                for i in targets { next.features[i].finish = swatch.finish() }
                try next.validate()
                draft = next
                alternative = nil
                requestRender()
            } catch { studio.problem = error.localizedDescription }
        }
    }
    private func export(pdf: Bool) {
        guard let scene = studio.scene, let device = studio.device else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [pdf ? .pdf : .png]
        panel.nameFieldStringValue = studio.title + (pdf ? " – Selections.pdf" : " – Options.png")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let (a, b) = pair(scene)
        let prices = includePrice && estimate?.lines.isEmpty == false ? estimate : nil
        let labels = [labelA, labelB]
        let report = Selections(
            project: draft, labels: labels, quote: FinishComparison(a: original, b: draft, scene: scene),
            costs: prices != nil)
        working = true
        exportProgress = 0
        saving = Task {
            defer {
                working = false
                saving = nil
            }
            do {
                let data: Data
                let first: CGImage
                let second: CGImage
                if traced && a.settings.section == nil {
                    first = try await radiance.photo(a, device: device, width: 1600, height: 1000, samples: 64) {
                        n, _ in
                        Task { @MainActor in exportProgress = Double(n) / 128 }
                    }
                    second = try await radiance.photo(b, device: device, width: 1600, height: 1000, samples: 64) {
                        n, _ in
                        Task { @MainActor in exportProgress = Double(64 + n) / 128 }
                    }
                } else {
                    first = try await renderer.photo(a, device: device, width: 1600)
                    second = try await renderer.photo(b, device: device, width: 1600)
                }
                try Task.checkCancellation()
                data = try await Task.detached {
                    if pdf { return try report.pdf(images: [first, second]) }
                    return try PresentationRenderer.sheet(first, second, labels: labels, costs: prices)
                }.value
                try Task.checkCancellation()
                try await Task.detached { try data.write(to: url, options: .atomic) }.value
                studio.status = "Saved " + url.lastPathComponent
            } catch is CancellationError { return } catch { studio.problem = error.localizedDescription }
        }
    }
}
