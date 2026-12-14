import Metal
import SwiftUI
import UniformTypeIdentifiers
import simd

struct WalkthroughView: View {
    @ObservedObject var session: WalkSession
    var body: some View {
        VStack(spacing: 0) {
            WalkBar(session: session)
            Separator()
            HStack(spacing: 0) {
                ZStack {
                    Ink.canvas
                    WalkViewport(session: session)
                    if session.refined {
                        WalkRefinement(session: session, motion: session.motion)
                    }
                    WalkOverlay(session: session)
                }.frame(minWidth: 505, maxWidth: .infinity, maxHeight: .infinity).clipped()
                if session.showPalette {
                    Separator(vertical: true)
                    LivePalette(session: session).frame(width: 298)
                }
            }
        }.font(.system(size: 12)).foregroundStyle(Ink.text).background(Ink.panel)
            .ignoresSafeArea(.container, edges: .top)
            .sheet(item: $session.panel) { panel in
                Group {
                    switch panel {
                    case .cost:
                        FinishQuoteView(
                            a: session.reference, b: session.project, scene: session.scene,
                            labels: (session.aName, session.bName), apply: session.setPriceBook)
                    case .saveLook, .saveView: WalkNaming(session: session, option: panel == .saveLook)
                    case .snapshot: WalkCapture(session: session)
                    case .tour: TourEditor(session: session)
                    }
                }.preferredColorScheme(.dark)
            }
    }
}

private struct WalkRefinement: View {
    @ObservedObject var session: WalkSession
    @ObservedObject var motion: WalkMotion
    var body: some View {
        if !motion.moving && session.panel == nil {
            RefinementLayer(
                input: session.renderInput, device: session.device, revision: session.revision,
                renderer: session.radiance)
        }
    }
}

private struct WalkBar: View {
    @ObservedObject var session: WalkSession
    @State private var options = false
    var body: some View {
        HStack(spacing: 9) {
            Color.clear.frame(width: 71)
            Image(systemName: "figure.walk").font(.system(size: 17, weight: .semibold)).foregroundStyle(Ink.blue)
            Text("Walkthrough").font(.system(size: 14, weight: .semibold))
            Separator(vertical: true).frame(height: 18).padding(.horizontal, 4)
            Menu {
                ForEach(session.levels) { l in
                    Button(l.name) { session.jump(level: l) }
                }
            } label: {
                Label(session.plan.level.name, systemImage: "square.3.layers.3d").lineLimit(1)
            }
            .menuStyle(.borderlessButton).fixedSize().frame(maxWidth: 140)
            Menu {
                Button("Save viewpoint…") { session.panel = .saveView }
                Button("Guided tour & movie…") { session.panel = .tour }
                Button("Reset entrance  R") { session.jump(level: session.plan.level) }
                if !session.stations.isEmpty {
                    Divider()
                    ForEach(session.stations) { pos in Button(pos.name) { session.visit(pos) } }
                    Divider()
                    Menu("Remove viewpoint") {
                        ForEach(session.stations) { pos in Button(pos.name) { session.removeStation(pos) } }
                    }
                }
            } label: {
                Label("Views", systemImage: "bookmark")
            }.menuStyle(.borderlessButton).fixedSize()
            Spacer(minLength: 2)
            TourControls(motion: session.motion, session: session)
            Glyph(icon: "map", tip: "Floor plan  M", active: session.showMap) { session.showMap.toggle() }
            Glyph(icon: "slider.horizontal.3", tip: "Camera and lighting", active: options) { options.toggle() }
                .popover(isPresented: $options, arrowEdge: .bottom) { WalkOptions(session: session) }
            Glyph(icon: "camera", tip: "Capture a photograph  P") { session.panel = .snapshot }
            Glyph(icon: "dollarsign.circle", tip: "Finish costs  C") { session.panel = .cost }
            Glyph(icon: "sidebar.right", tip: "Toggle materials  H", active: session.showPalette) {
                session.showPalette.toggle()
            }
            Button {
                session.close()
            } label: {
                Label("Exit walk", systemImage: "rectangle.portrait.and.arrow.right").fontWeight(.semibold)
                    .padding(.horizontal, 13).frame(height: 30).background(
                        Ink.active, in: RoundedRectangle(cornerRadius: 7))
            }.buttonStyle(.plain).help("Return to modeling  Esc")
        }.padding(.trailing, 14).frame(height: 51).background(DragBar()).background(Ink.panel)
    }
}

private struct WalkOptions: View {
    @ObservedObject var session: WalkSession
    private var pose: WalkPose { session.motion.pose }
    @State private var eye = 1580.0
    @State private var fov = 63.0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTag("Camera")
            Picker(
                "Eye height",
                selection: Binding(
                    get: { eye },
                    set: { h in
                        session.setEye(h)
                        eye = session.motion.pose.eyeHeight
                    })
            ) {
                ForEach([1150.0, 1400, 1580, 1750, 1900], id: \.self) { v in
                    Text(session.project.units.length(v)).tag(v)
                }
            }
            HStack {
                Text("Field of view")
                Slider(value: $fov, in: 38...90, onEditingChanged: { now in if !now { session.setFOV(fov) } })
                Text(fov.display(0) + "°").monospacedDigit()
            }
            HStack {
                Text("Speed")
                Slider(value: $session.speed, in: 450...2800)
                Text((session.speed / 1000).display(1) + " m/s").monospacedDigit()
            }
            Toggle(
                "Respect walls and openings",
                isOn: Binding(get: { session.collisions }, set: { _ in session.toggleCollision() }))
            Toggle("Show navigation controls", isOn: $session.showControls)
            Separator()
            SectionTag("Presentation")
            Picker("Light", selection: $session.mood) {
                ForEach(LightMood.allCases) { m in Text(m.rawValue).tag(m) }
            }
            HStack {
                Text("Rotate sun")
                Slider(value: $session.sunRotation, in: -180...180, step: 1)
                Text(session.sunRotation.display(0) + "°").monospacedDigit().frame(width: 45)
            }
            Picker("Outside", selection: $session.backdrop) {
                ForEach([Backdrop.garden, .paper, .slate, .midnight]) { b in Text(b.rawValue).tag(b) }
            }
            HStack {
                Text("Exposure")
                Slider(value: $session.exposure, in: 0.4...2.4)
                Text(session.exposure.display(2))
            }
            Toggle("Preview ceiling & downlights", isOn: $session.ceiling).disabled(session.plan.ceiling == nil)
            Toggle("Ray trace when stationary", isOn: $session.refined).disabled(!session.device.gpu.supportsRaytracing)
            Text("Ceiling and lighting are visual aids. They do not add geometry or change takeoffs.")
                .font(.system(size: 11)).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
        }.padding(18).frame(width: 308).font(.system(size: 12)).onAppear {
            session.motion.halt()
            eye = pose.eyeHeight
            fov = pose.fieldOfView
        }.preferredColorScheme(.dark)
    }
}

private struct WalkOverlay: View {
    @ObservedObject var session: WalkSession
    var body: some View {
        VStack(spacing: 8) {
            HStack(alignment: .top) {
                if session.showMap {
                    WalkMapView(session: session, motion: session.motion).frame(width: 192, height: 151).floating()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 3) {
                        side("A", session.aName, active: session.showingA) { session.show(true) }
                        side("B", session.bName, active: !session.showingA) { session.show(false) }
                    }.padding(4).floating()
                    if !session.showPalette {
                        CostBadge(comparison: session.quote) { session.panel = .cost }.frame(width: 233).floating()
                    }
                }
            }
            Spacer()
            if let message = session.message {
                Text(message).fontWeight(.medium).padding(.horizontal, 14).padding(.vertical, 9).floating()
            }
            if session.showControls {
                HStack(alignment: .bottom, spacing: 14) {
                    VStack(spacing: 3) {
                        ControlPadButton(session: session, control: .forward, icon: "chevron.up", label: "Forward")
                        HStack(spacing: 3) {
                            ControlPadButton(session: session, control: .left, icon: "chevron.left", label: "Step left")
                            ControlPadButton(session: session, control: .backward, icon: "chevron.down", label: "Back")
                            ControlPadButton(
                                session: session, control: .right, icon: "chevron.right", label: "Step right")
                        }
                    }.padding(6).floating()
                    VStack(alignment: .leading, spacing: 5) {
                        Text("WASD to move     ·     Drag to look     ·     Click a surface")
                        Text("Space to compare     ·     Shift for speed     ·     Esc to exit")
                            .foregroundStyle(Ink.hint)
                    }.font(.system(size: 11, weight: .medium)).padding(.horizontal, 13).padding(.vertical, 9).floating()
                        .allowsHitTesting(false)
                    Spacer()
                }
            }
        }.padding(16)
    }
    private func side(_ id: String, _ name: String, active: Bool, action: @escaping () -> Void) -> some View {
        ToolButton(active: active, tip: "View " + name + "  Space", action: action) {
            HStack(spacing: 7) {
                Text(id).fontWeight(.bold)
                Text(name).lineLimit(1).frame(maxWidth: 97)
            }.padding(.horizontal, 8).frame(height: 31)
        }
    }
}

private struct ControlPadButton: View {
    @ObservedObject var session: WalkSession
    var control: WalkControl
    var icon: String
    var label: String
    @GestureState private var down = false
    var body: some View {
        Image(systemName: icon).font(.system(size: 13, weight: .bold)).frame(width: 33, height: 30)
            .background(down ? Ink.active : Ink.well, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle()).gesture(
                DragGesture(minimumDistance: 0).updating($down) { _, value, _ in value = true }
            )
            .onChange(of: down) { _, v in session.motion.set(control, down: v) }
            .onDisappear { session.motion.set(control, down: false) }
            .accessibilityLabel(label).accessibilityAddTraits(.isButton)
            .accessibilityAction {
                session.motion.set(control, down: true)
                session.step(seconds: 0.1)
                session.motion.set(control, down: false)
            }
    }
}

private struct WalkMapView: View {
    @ObservedObject var session: WalkSession
    @ObservedObject var motion: WalkMotion
    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { proxy in
                let map = session.plan
                let t = PlanTransform(points: [map.lo, map.hi], size: proxy.size, inset: 10)
                Canvas { ctx, size in
                    let corners = [map.lo, Point2(map.hi.x, map.lo.y), map.hi, Point2(map.lo.x, map.hi.y)]
                    var border = Path()
                    border.addLines(corners.map(t.screen))
                    border.closeSubpath()
                    ctx.fill(border, with: .color(Ink.well))
                    ctx.stroke(border, with: .color(Ink.stroke))
                    for box in map.obstacles {
                        var path = Path()
                        path.addLines(box.corners.map(t.screen))
                        path.closeSubpath()
                        ctx.fill(path, with: .color(box.isWall ? Ink.text : Ink.hint.opacity(0.48)))
                        if box.isWall { ctx.stroke(path, with: .color(Ink.text), lineWidth: 0.65) }
                    }
                    if !motion.route.isEmpty {
                        var path = Path()
                        path.addLines(([motion.pose.position] + motion.route).map(t.screen))
                        ctx.stroke(path, with: .color(Ink.amber), style: StrokeStyle(lineWidth: 1.6, dash: [4, 2]))
                    }
                    if let tour = motion.tour {
                        var path = Path()
                        path.addLines(tour.path.map { t.screen($0.to.position) })
                        ctx.stroke(path, with: .color(Ink.green), style: StrokeStyle(lineWidth: 1.4, dash: [4, 2]))
                    }
                    let p = t.screen(motion.pose.position)
                    let a = motion.pose.yaw
                    let r = max(14, min(42, min(size.width, size.height) * 0.32))
                    var cone = Path()
                    cone.move(to: p)
                    for j in 0...20 {
                        let b = a + Double(j - 10) * 0.068
                        cone.addLine(to: CGPoint(x: p.x + cos(b) * r, y: p.y - sin(b) * r))
                    }
                    cone.closeSubpath()
                    ctx.fill(cone, with: .color(Ink.blue.opacity(0.32)))
                    let dot = Path(ellipseIn: CGRect(x: p.x - 4.3, y: p.y - 4.3, width: 8.6, height: 8.6))
                    ctx.fill(dot, with: .color(Ink.blue))
                    ctx.stroke(dot, with: .color(.white), lineWidth: 1.5)
                }.contentShape(Rectangle()).onTapGesture { p in
                    if NSEvent.modifierFlags.contains(.option) {
                        session.teleport(t.world(p))
                    } else {
                        session.walkTo(t.world(p))
                    }
                }
            }
            if !motion.route.isEmpty {
                Button("Stop walking") { motion.stopRoute() }.controlSize(.mini).padding(.bottom, 5)
            } else {
                Text(session.collisions ? "Click to walk · ⌥ click to jump" : "Free movement · walls off")
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(session.collisions ? Ink.hint : Ink.amber)
                    .padding(.bottom, 8)
            }
        }.accessibilityLabel("Walkthrough floor plan")
    }
}

private struct LivePalette: View {
    @ObservedObject var session: WalkSession
    private var price: FinishComparison { session.quote }
    @State private var adding = false
    @State private var displayForecast = true
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTag("Finish options")
            Picker("A", selection: Binding(get: { session.aID }, set: session.setReference)) {
                Text("On entry").tag(UUID?.none)
                ForEach(session.options) { option in Text(option.name).tag(Optional(option.id)) }
            }
            HStack {
                Picker("B", selection: Binding(get: { session.bID }, set: session.setAlternative)) {
                    Text("Live finishes").tag(UUID?.none)
                    ForEach(session.options) { option in Text(option.name).tag(Optional(option.id)) }
                }
                Glyph(icon: "plus", tip: "Save live finishes as an option") { session.panel = .saveLook }
            }
            CostBadge(comparison: price) { session.panel = .cost }
            if !price.lines.isEmpty {
                HStack {
                    Text("A  " + FinishComparison.money(price.subtotalA))
                    Spacer()
                    Text("B  " + FinishComparison.money(price.subtotalB))
                }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(Ink.hint)
                if price.partial {
                    Text("Priced subtotals only · review missing prices").foregroundStyle(Ink.amber).font(.caption)
                }
            }
            Separator()
            if session.showingA {
                Label("Reference is read-only", systemImage: "lock").foregroundStyle(Ink.hint)
                Button("Return to live finishes") { session.show(false) }
                Spacer()
            } else {
                controls
                HStack(spacing: 3) {
                    Toggle("Preview B − A", isOn: $displayForecast).controlSize(.small)
                        .help(
                            "Numbers under each swatch predict the whole configuration difference if applied to this selection."
                        )
                    Spacer()
                    if adding { ProgressView().controlSize(.mini) }
                    Button("Add photo…", action: addSample).controlSize(.small).disabled(
                        adding || session.targets.isEmpty)
                }
                swatches
            }
            Separator()
            HStack {
                Glyph(icon: "arrow.uturn.backward", tip: "Undo") { session.owner?.undoManager?.undo() }.disabled(
                    session.owner?.undoManager?.canUndo != true)
                Glyph(icon: "arrow.uturn.forward", tip: "Redo") { session.owner?.undoManager?.redo() }.disabled(
                    session.owner?.undoManager?.canRedo != true)
                Spacer()
                Button("Restore entry finishes") { session.setAlternative(nil) }.controlSize(.small)
            }
        }.padding(14).background(Ink.panel)
    }
    @ViewBuilder private var controls: some View {
        HStack {
            SectionTag("Change B")
            Spacer()
            Menu {
                ForEach(session.categories) { c in Button(c.rawValue) { session.choose(c) } }
            } label: {
                Label(session.activeScope?.rawValue ?? "Choose surface", systemImage: "square.3.layers.3d")
            }
            .menuStyle(.borderlessButton).fixedSize()
        }
        if let part = session.part {
            HStack(spacing: 8) {
                FinishSample(finish: part.finish).frame(width: 32, height: 32).clipShape(
                    RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 2) {
                    Text(part.name).fontWeight(.semibold).lineLimit(1)
                    Text(part.finish.name + " · \(session.targets.count) selected").font(.system(size: 11))
                        .foregroundStyle(Ink.hint).lineLimit(1)
                }
            }
            Picker("Apply to", selection: $session.scope) {
                ForEach(FinishScope.allCases) { s in
                    Text(s.rawValue).tag(s)
                        .disabled((s == .assembly && part.group == nil) || (s != .one && session.activeScope == nil))
                }
            }.pickerStyle(.segmented).labelsHidden()
            if session.activeScope == nil
                || (part.component?.category == .slab && session.project.flooredLevels.contains(session.plan.level.id))
            {
                Text("Outside this finish estimate").font(.caption).foregroundStyle(Ink.amber)
            } else {
                Text(scopeDescription).font(.system(size: 11)).foregroundStyle(Ink.hint).lineLimit(2)
            }
        } else {
            Text("Click a surface or choose a finish category.").foregroundStyle(Ink.hint)
        }
    }
    private var scopeDescription: String {
        switch session.scope {
        case .one: "This part only"
        case .assembly: "Same category in " + (session.groupTitle ?? "this group")
        case .kind: "Same category on " + session.plan.level.name
        }
    }
    private func addSample() {
        session.motion.halt()
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png, .tiff, .heic]
        panel.message = "Choose an evenly lit finish sample. A reduced copy is saved with the model."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ids = session.targets
        adding = true
        Task {
            defer { adding = false }
            do {
                let sample = try await Task.detached(priority: .userInitiated) {
                    try SurfaceSample.make(
                        Folio.read(url, limit: 32 * 1024 * 1024), name: url.deletingPathExtension().lastPathComponent)
                }.value
                guard session.owner?.walk === session else { return }
                guard session.targets == ids else {
                    session.tell("Selection changed. Please choose the sample again.")
                    return
                }
                try session.importSurface(sample)
            } catch { session.tell(error.localizedDescription) }
        }
    }
    @ViewBuilder private func forecastLabel(_ target: Finish, _ forecast: SwatchForecast?) -> some View {
        if let forecast {
            let change = forecast.delta(applying: target)
            Text(FinishComparison.money(change, signed: true))
                .foregroundStyle(change == nil ? Ink.amber : ((change ?? 0) < 0 ? Ink.green : Ink.hint))
                .font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(0.70).monospacedDigit()
        }
    }
    private var swatches: some View {
        let forecast =
            displayForecast
            ? SwatchForecast(price, project: session.project, scene: session.scene, ids: session.targets) : nil
        let chosen = session.part?.finish
        let enabled = !session.targets.isEmpty
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 12) {
                ForEach(session.project.samples ?? []) { sample in
                    if let image = NSImage(data: sample.data) {
                        Button {
                            session.apply(sample.finish())
                        } label: {
                            VStack(spacing: 4) {
                                Image(nsImage: image).resizable().scaledToFill().frame(height: 49)
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                Text(sample.name).lineLimit(1).font(.system(size: 10))
                                forecastLabel(sample.finish(), forecast)
                            }
                        }.buttonStyle(.plain)
                    }
                }
                ForEach(Finish.sorted(for: session.activeScope), id: \.name) { finish in
                    Button {
                        session.apply(finish)
                    } label: {
                        VStack(spacing: 4) {
                            FinishSample(finish: finish).frame(height: 49)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6).stroke(
                                        chosen == finish ? Ink.blue : Ink.stroke, lineWidth: chosen == finish ? 2 : 1))
                            Text(finish.name).font(.system(size: 10, weight: .medium)).lineLimit(1).minimumScaleFactor(
                                0.8)
                            forecastLabel(finish, forecast)
                        }
                    }.buttonStyle(.plain).help(finish.name)
                }
            }.padding(.trailing, 4)
        }.disabled(!enabled)
    }
}

private struct WalkNaming: View {
    @ObservedObject var session: WalkSession
    let option: Bool
    @State private var name = ""
    @State private var problem: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(option ? "Save option B" : "Save viewpoint").font(.headline)
            Text(
                option
                    ? "Keep this finish and visibility configuration in the model."
                    : "Remember the floor, position, camera direction and field of view."
            )
            .font(.callout).foregroundStyle(Ink.hint)
            TextField("Name", text: $name).textFieldStyle(.roundedBorder)
            if let problem { Text(problem).foregroundStyle(Ink.amber) }
            HStack {
                Spacer()
                Button("Cancel") { session.panel = nil }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        if option { try session.saveLook(name) } else { try session.saveStation(name) }
                        session.panel = nil
                    } catch { problem = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(
                    name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 385)
    }
}
