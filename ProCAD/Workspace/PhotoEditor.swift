import Metal
import SwiftUI
import UniformTypeIdentifiers

struct PhotoEditor: View {
    @ObservedObject var studio: Studio
    @State private var angle: Angle?
    @State private var grid = false
    @State private var mode = PhotoQuality.fine
    @State private var mood = LightMood.daylight
    @State private var radiance = Radiance()
    @State private var exportTask: Task<Void, Never>?
    @State private var completed = 0
    private var canTrace: Bool {
        studio.device?.gpu.supportsRaytracing == true && studio.settings.section == nil
            && studio.settings.style != .wire
    }
    private var traced: Bool { mode != .live && canTrace }
    @State private var background: Backdrop = .midnight
    @State private var perspective = false
    @State private var width = 2400
    @State private var image: CGImage?
    @State private var working = false

    private var input: RenderInput? {
        guard var input = studio.renderInput else { return nil }
        input.selection = nil
        input.settings.grid = grid && !traced
        input.settings.mood = mood
        if traced { input.settings.style = .photograph }
        input.settings.backdrop = background
        input.settings.camera.perspective = perspective
        if let angle { input.settings.camera.look(angle) }
        if angle != nil || perspective != studio.settings.camera.perspective {
            input.settings.camera.fit(studio.bounds, aspect: 1.5)
        } else {
            input.settings.camera.span *= max(1, studio.aspect / 1.5)
        }
        return input
    }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "camera", title: "Capture photo",
                subtitle: traced
                    ? "Ray-traced 3:2 PNG with indirect lighting, reflections and soft shadows."
                    : "Live 3:2 PNG using viewport lighting, grid and section settings.")
            HStack(spacing: 18) {
                ZStack {
                    Ink.canvas
                    if let image {
                        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        ProgressView()
                    }
                }.frame(width: 510, height: 340).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 13) {
                    SectionTag("Camera")
                    Picker("Angle", selection: $angle) {
                        Text("Current view").tag(Angle?.none)
                        ForEach(Angle.allCases) { a in Text(a.rawValue).tag(Optional(a)) }
                    }
                    Picker("Scene", selection: $background) {
                        ForEach(Backdrop.allCases) { b in Text(b.rawValue).tag(b) }
                    }
                    Picker("Light", selection: $mood) {
                        ForEach(LightMood.allCases) { m in Text(m.rawValue).tag(m) }
                    }
                    Toggle("Perspective", isOn: $perspective)
                    Toggle("Include grid", isOn: $grid).disabled(traced)
                    Separator()
                    Picker("Detail", selection: $mode) {
                        ForEach(PhotoQuality.allCases) { q in Text(q.label).tag(q).disabled(q != .live && !canTrace) }
                    }.labelsHidden()
                    if !canTrace {
                        Text("Use a shaded view without a section to enable ray tracing.").font(.caption)
                            .foregroundStyle(Ink.hint)
                    }
                    if working && traced {
                        ProgressView(value: Double(completed), total: Double(mode.rawValue))
                    }
                    SectionTag("Resolution")
                    Picker("Pixels", selection: $width) {
                        ForEach([1200, 2400, 3600], id: \.self) { n in Text("\(String(n)) × \(String(n*2/3))").tag(n) }
                    }.labelsHidden()
                    Spacer()
                }.frame(width: 223, height: 325)
            }.padding(18).disabled(working)
            if let exportTask {
                HStack {
                    Text("Rendering · \(completed) of \(mode.rawValue) samples").font(.callout)
                    Button("Stop rendering") { exportTask.cancel() }
                }.padding(.bottom, 8)
            }
            EditorActions(studio: studio, primary: "Save PNG…", enabled: image != nil, progress: working, action: save)
        }.frame(width: 804)
            .onDisappear { exportTask?.cancel() }
            .interactiveDismissDisabled(working)
            .onAppear {
                mood = studio.settings.mood
                mode = canTrace ? .fine : .live
                background = studio.settings.backdrop
                perspective = studio.settings.camera.perspective
            }
            .task(id: input?.settings) {
                guard let input, let device = studio.device else { return }
                do {
                    try await Task.sleep(for: .milliseconds(70))
                    let preview = try await Task.detached(priority: .userInitiated) {
                        try ProVision(device: device).photo(input, width: 1020, height: 680)
                    }.value
                    if !Task.isCancelled { image = preview }
                    if traced {
                        let photo = try await radiance.photo(
                            input, device: device, width: 900, height: 600, samples: 12)
                        if !Task.isCancelled { image = photo }
                    }
                } catch is CancellationError { return } catch { studio.problem = error.localizedDescription }
            }
    }
    private func save() {
        guard let input, let device = studio.device else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = studio.title + " – " + (angle?.rawValue ?? "View") + ".png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let w = width
        let samples = traced ? mode.rawValue : 0
        working = true
        completed = 0
        exportTask = Task {
            defer {
                working = false
                exportTask = nil
            }
            do {
                let result: CGImage
                if samples > 0 {
                    result = try await radiance.photo(
                        input, device: device, width: w, height: w * 2 / 3, samples: samples
                    ) { n, _ in
                        Task { @MainActor in completed = n }
                    }
                } else {
                    result = try await Task.detached(priority: .userInitiated) {
                        try ProVision(device: device).photo(input, width: w, height: w * 2 / 3)
                    }.value
                }
                let data = try await Task.detached { try ProVision.png(result) }.value
                try Task.checkCancellation()
                try await Task.detached { try data.write(to: url, options: .atomic) }.value
                studio.status = "Saved " + url.lastPathComponent
                studio.editor = nil
            } catch is CancellationError { return } catch { studio.problem = error.localizedDescription }
        }
    }
}
