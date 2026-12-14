import SwiftUI
import UniformTypeIdentifiers

struct TourControls: View {
    @ObservedObject var motion: WalkMotion
    let session: WalkSession
    var body: some View {
        if let program = motion.tour {
            HStack(spacing: 4) {
                Text(program.leg(at: motion.elapsed).label).lineLimit(1).frame(maxWidth: 127, alignment: .trailing)
                Text("\(Int(motion.elapsed)) / \(Int(ceil(program.duration))) s").font(.caption).monospacedDigit()
                    .foregroundStyle(Ink.hint)
                Glyph(
                    icon: motion.paused ? "play.fill" : "pause.fill", tip: motion.paused ? "Resume tour" : "Pause tour",
                    size: 23, action: motion.pauseOrResume)
                Glyph(icon: "stop.fill", tip: "Stop tour  Esc", size: 23, action: motion.stopRoute)
            }.padding(.horizontal, 5).insetWell()
        } else {
            ToolButton(tip: "Guided tour and movie") {
                session.panel = .tour
            } label: {
                Label("Tour", systemImage: "play.rectangle").padding(.horizontal, 6).frame(height: 29)
            }
        }
    }
}

struct TourEditor: View {
    @ObservedObject var session: WalkSession
    @State private var stations: [ViewStation]
    @State private var included: Set<UUID>
    @State private var speed = 1550.0
    @State private var pause = 1.25
    @State private var width = 1600
    @State private var pair = false
    @State private var captions = true
    @State private var cost = false
    @State private var route: ClientRoute?
    @State private var compiled: Request?
    @State private var exporting: Task<Void, Never>?
    @State private var percent = 0.0
    @State private var error: String?
    private struct Request: Equatable {
        let views: [ViewStation]
        let speed, pause: Double
    }
    private var request: Request {
        Request(views: stations.filter { included.contains($0.id) }, speed: speed, pause: pause)
    }
    private var sameGeometry: Bool {
        session.project.features.elementsEqual(session.reference.features) {
            $0.id == $1.id && $0.visible == $1.visible
        }
    }
    init(session: WalkSession) {
        self.session = session
        let stops = session.stations.filter { $0.level == session.plan.level.id }
        _stations = State(initialValue: stops)
        _included = State(initialValue: Set(stops.prefix(24).map(\.id)))
    }
    var body: some View {
        let key = request
        let valid = compiled == key && route != nil && exporting == nil
        VStack(spacing: 0) {
            EditorHeader(
                icon: "play.rectangle", title: "Promenade · Guided tour",
                subtitle: "Travel between saved views on " + session.plan.level.name
                    + " with a checked route. Export the live Metal view as a silent MP4.")
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 13) {
                    SectionTag("Stops in play order")
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(Array(stations.enumerated()), id: \.element.id) { i, view in
                                HStack(spacing: 7) {
                                    Toggle(
                                        "",
                                        isOn: Binding(
                                            get: { included.contains(view.id) },
                                            set: { add in
                                                if add { included.insert(view.id) } else { included.remove(view.id) }
                                            })
                                    ).labelsHidden()
                                    Text(String(i + 1)).foregroundStyle(Ink.hint).monospacedDigit()
                                    Text(view.name).lineLimit(1)
                                    Spacer(minLength: 3)
                                    Glyph(icon: "chevron.up", tip: "Move up", size: 22) {
                                        if i > 0 { stations.swapAt(i, i - 1) }
                                    }.disabled(i == 0)
                                    Glyph(icon: "chevron.down", tip: "Move down", size: 22) {
                                        if i + 1 < stations.count { stations.swapAt(i, i + 1) }
                                    }.disabled(i + 1 >= stations.count)
                                }.padding(8).insetWell()
                            }
                        }
                    }.frame(height: 163)
                    if stations.count < 2 {
                        Text("Save at least two viewpoints on this level using Views → Save viewpoint.")
                            .foregroundStyle(Ink.amber)
                        Button("Save this viewpoint…") { session.panel = .saveView }
                    } else {
                        let duration = (route?.duration ?? 0) * (pair ? 2 : 1)
                        Readout(label: "Travel distance", value: session.project.units.length(route?.distance ?? 0))
                        Readout(label: "Movie duration", value: valid ? duration.display(1) + " s" : "—")
                    }
                    Text("You can change finishes during playback. Moving manually or pressing Esc stops the route.")
                        .font(.callout).foregroundStyle(Ink.hint)
                    Spacer()
                }.padding(16).frame(width: 376)
                Separator(vertical: true)
                VStack(alignment: .leading, spacing: 11) {
                    SectionTag("Timing")
                    Readout(label: "Travel speed", value: (speed / 1000).display(2) + " m/s")
                    Slider(value: $speed, in: 600...2500, step: 50)
                    Readout(label: "Pause at viewpoints", value: pause.display(2) + " s")
                    Slider(value: $pause, in: 0.5...5, step: 0.25)
                    Separator()
                    SectionTag("Movie")
                    Picker("Frame", selection: $width) {
                        ForEach([960, 1280, 1600, 1920], id: \.self) { n in
                            Text(String(n) + " × " + String(n * 9 / 16)).tag(n)
                        }
                    }
                    Toggle("Repeat route for A and B", isOn: $pair).disabled(!sameGeometry)
                    if !sameGeometry {
                        Text("Use the same visible geometry in A and B for matched tours.").font(.caption)
                            .foregroundStyle(Ink.amber)
                    }
                    Toggle("Include viewpoint captions", isOn: $captions)
                    Toggle("Include finish prices", isOn: $cost).disabled(
                        !pair || !captions || session.quote.lines.isEmpty)
                    Text("H.264  ·  30 fps  ·  16:9").font(.callout).foregroundStyle(Ink.hint)
                    Spacer()
                }.padding(16).frame(width: 316)
            }.frame(height: 360).disabled(exporting != nil)
            if let error {
                Text(error).font(.callout).foregroundStyle(Ink.amber).padding(.horizontal, 18).padding(.bottom, 9)
            }
            Separator()
            HStack(spacing: 12) {
                if let exporting {
                    ProgressView(value: percent).frame(width: 205)
                    Text("Encoding \(Int(100*percent))%").monospacedDigit()
                    Spacer()
                    Button("Stop") { exporting.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Export MP4…") { if let route { save(route) } }.disabled(!valid || pair && !sameGeometry)
                    Spacer()
                    Button("Cancel") { session.panel = nil }.keyboardShortcut(.cancelAction)
                    Button("Play tour") { if let route { session.play(route) } }.disabled(!valid)
                        .buttonStyle(.borderedProminent).tint(Ink.active).keyboardShortcut(.defaultAction)
                }
            }.padding(16).controlSize(.large)
        }
        .frame(width: 693).background(Ink.panel).interactiveDismissDisabled(exporting != nil)
        .task(id: key) { await prepare(key) }
        .onDisappear { exporting?.cancel() }
    }
    private func prepare(_ key: Request) async {
        error = nil
        route = nil
        compiled = nil
        if key.views.count < 2 {
            if stations.count >= 2 { error = "Select at least two stops." }
            return
        }
        do {
            try await Task.sleep(for: .milliseconds(125))
            let p = session.current
            let scene = session.scene
            let job = Task.detached(priority: .userInitiated) {
                try ClientRoute(project: p, scene: scene, stations: key.views, speed: key.speed, pause: key.pause)
            }
            let planned = try await withTaskCancellationHandler(
                operation: { try await job.value }, onCancel: { job.cancel() })
            try Task.checkCancellation()
            route = planned
            compiled = key
        } catch is CancellationError { return } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
    private func save(_ tour: ClientRoute) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = session.project.name + " – Tour.mp4"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let current = session.renderInput
        let eyes =
            pair
            ? [session.reference, session.project].map {
                RenderInput(scene: session.scene, project: $0, settings: current.settings)
            } : [current]
        let titles = pair ? [session.aName, session.bName] : [session.showingA ? session.aName : session.bName]
        let movie = ClientMovie(
            route: tour, inputs: eyes, names: titles, comparison: pair && cost ? session.quote : nil,
            captioned: captions)
        let device = session.device
        let size = width
        let report: @Sendable (Double) -> Void = { fraction in Task { @MainActor in percent = fraction } }
        error = nil
        percent = 0
        exporting = Task {
            defer { exporting = nil }
            let worker = Task.detached(priority: .utility) {
                try movie.save(url, device: device, width: size, progress: report)
            }
            do {
                try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { worker.cancel() })
                session.panel = nil
                session.tell("Saved " + url.lastPathComponent)
            } catch is CancellationError { self.error = "Export canceled." } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
