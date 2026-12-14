import Metal
import SwiftUI
import UniformTypeIdentifiers

struct WalkCapture: View {
    @ObservedObject var session: WalkSession
    @State private var quality = PhotoQuality.photo
    @State private var pair = false
    @State private var pdf = false
    @State private var costs = true
    @State private var width = 1600
    @State private var task: Task<Void, Never>?
    @State private var progress = 0.0
    @State private var failure: String?
    @State private var preview: CGImage?

    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "camera", title: "Walkthrough photograph",
                subtitle: "Keep this viewpoint or compare both material configurations from the same position.")
            HStack(spacing: 18) {
                ZStack {
                    Ink.canvas
                    if let preview {
                        Image(decorative: preview, scale: 1).resizable().scaledToFit()
                    } else {
                        ProgressView()
                    }
                }.frame(width: 448, height: 280).clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 14) {
                    Picker("Quality", selection: $quality) {
                        ForEach(PhotoQuality.allCases) { q in
                            Text(q.label).tag(q).disabled(q != .live && !session.device.gpu.supportsRaytracing)
                        }
                    }.labelsHidden()
                    Toggle("Side-by-side A/B", isOn: $pair)
                    if pair {
                        Toggle("Client review PDF", isOn: $pdf)
                        Toggle("Include cost comparison", isOn: $costs).disabled(session.quote.lines.isEmpty)
                        Text(
                            pdf
                                ? "11 × 8.5 in · Finish schedule"
                                : (costs && !session.quote.lines.isEmpty ? "3,220 × 1,192 px" : "3,220 × 1,110 px"))
                    } else {
                        Picker("Resolution", selection: $width) {
                            ForEach([1280, 1600, 2400, 3200], id: \.self) { n in
                                Text("\(String(n)) × \(String(n*5/8))").tag(n)
                            }
                        }.labelsHidden()
                    }
                    Text(
                        "The image uses the walkthrough lighting and a 16:10 frame. A higher sample count reduces noise and takes longer."
                    )
                    .font(.callout).foregroundStyle(Ink.hint)
                    Spacer()
                }.frame(width: 234, height: 267).disabled(task != nil)
            }.padding(16)
            if let failure { Text(failure).foregroundStyle(Ink.amber).padding(.horizontal) }
            Separator()
            HStack {
                if task != nil {
                    ProgressView(value: progress).frame(width: 215)
                    Text("\(Int(progress*100))%").monospacedDigit()
                }
                Spacer()
                Button(task == nil ? "Cancel" : "Stop") {
                    if let task { task.cancel() } else { session.panel = nil }
                }.keyboardShortcut(.cancelAction)
                Button(pair && pdf ? "Save PDF…" : "Save PNG…", action: save).disabled(task != nil).keyboardShortcut(
                    .defaultAction)
            }.padding(16)
        }.frame(width: 740).background(Ink.panel).interactiveDismissDisabled(task != nil)
            .onDisappear { task?.cancel() }
            .task(id: task != nil) {
                guard task == nil else { return }
                if !session.device.gpu.supportsRaytracing { quality = .live }
                let input = session.renderInput
                let device = session.device
                do {
                    preview = try await PresentationRenderer().photo(input, device: device, width: 896)
                    if session.refined {
                        preview = try await session.radiance.photo(
                            input, device: device, width: 896, height: 560, samples: 10)
                    }
                } catch is CancellationError {} catch { failure = error.localizedDescription }
            }
    }
    private func save() {
        let panel = NSSavePanel()
        let review = pair && pdf
        panel.allowedContentTypes = [review ? .pdf : .png]
        panel.nameFieldStringValue =
            session.project.name
            + (review ? " – Selections.pdf" : (pair ? " – Finish options.png" : " – Walkthrough.png"))
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let current = session.renderInput
        let input: [RenderInput]
        do { input = pair ? try session.matchingViews() : [current] } catch {
            failure = error.localizedDescription
            return
        }
        let dim = pair ? 1600 : width
        let count = quality.rawValue
        let device = session.device
        let labels = [session.aName, session.bName]
        let prices = costs && !session.quote.lines.isEmpty ? session.quote : nil
        let report = Selections(project: session.project, labels: labels, quote: session.quote, costs: prices != nil)
        progress = 0
        failure = nil
        task = Task {
            defer { task = nil }
            do {
                let raster = PresentationRenderer()
                var images = [CGImage]()
                for (i, frame) in input.enumerated() {
                    try Task.checkCancellation()
                    let result: CGImage
                    if count == 0 {
                        result = try await raster.photo(frame, device: device, width: dim)
                    } else {
                        result = try await session.radiance.photo(
                            frame, device: device, width: dim, height: dim * 5 / 8, samples: count
                        ) { step, _ in
                            Task { @MainActor in
                                progress = (Double(i) + Double(step) / Double(count)) / Double(input.count)
                            }
                        }
                    }
                    images.append(result)
                }
                let finished = images
                let data = try await Task.detached(priority: .userInitiated) {
                    if review { return try report.pdf(images: finished) }
                    if finished.count == 2 {
                        return try PresentationRenderer.sheet(finished[0], finished[1], labels: labels, costs: prices)
                    }
                    return try ProVision.png(finished[0])
                }.value
                try Task.checkCancellation()
                try await Task.detached { try data.write(to: url, options: .atomic) }.value
                session.tell("Saved " + url.lastPathComponent)
                session.panel = nil
            } catch is CancellationError { progress = 0 } catch { failure = error.localizedDescription }
        }
    }
}
