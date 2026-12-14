import Combine
import SwiftUI

/// A suspended Metal pass may complete after an edit. Stamp previews with
/// the requesting camera and revision before making any image visible.
private struct PreviewKey: Equatable {
    let camera: ViewSettings
    let revision: Int
    let width: Int
    let height: Int
    let enabled: Bool
}

@MainActor private final class Development: ObservableObject {
    @Published var image: CGImage?
    @Published var count = 0
    @Published var error: String?
    private(set) var key: PreviewKey?
    private var token = UUID()
    func develop(_ id: PreviewKey, _ input: RenderInput, device: VisionDevice, renderer: Radiance, samples: Int) async {
        let ticket = UUID()
        token = ticket
        key = id
        image = nil
        count = 0
        error = nil
        guard id.enabled, id.width > 0, id.height > 0 else { return }
        do {
            try await Task.sleep(for: .milliseconds(270))
            let image = try await renderer.photo(
                input, device: device, width: id.width, height: id.height, samples: samples
            ) { [weak self] n, preview in
                Task { @MainActor in
                    guard let self, self.token == ticket, n >= self.count else { return }
                    if let preview { self.image = preview }
                    self.count = n
                }
            }
            try Task.checkCancellation()
            if ticket == token {
                self.image = image
                count = samples
            }
        } catch is CancellationError { return } catch { if ticket == token { self.error = error.localizedDescription } }
    }
}

/// Sits above the live renderer, preserving native click and drag routing.
/// During any movement the current live drawable is immediately visible.
struct RefinementLayer: View {
    let input: RenderInput
    let device: VisionDevice
    let revision: Int
    let renderer: Radiance
    var samples = 24
    var enabled = true
    @StateObject private var development = Development()
    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let factor = min(1.5, 1120 / max(1, max(size.width, size.height)))
            let id = PreviewKey(
                camera: input.settings, revision: revision, width: Int((size.width * factor).rounded()),
                height: Int((size.height * factor).rounded()), enabled: enabled && !input.interactive)
            ZStack(alignment: .bottomTrailing) {
                if id.enabled && id == development.key {
                    if let image = development.image {
                        Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height)
                    }
                    if let error = development.error {
                        Text(error).font(.system(size: 11)).padding(9).floating().padding(12)
                    } else if development.count > 0 && development.count < samples {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                            Text("Refining  \(development.count)/\(samples)").monospacedDigit()
                        }.font(.system(size: 10, weight: .medium)).padding(.horizontal, 8).padding(.vertical, 5)
                            .background(.black.opacity(0.55), in: Capsule()).foregroundStyle(.white).padding(12)
                    }
                }
            }.frame(width: size.width, height: size.height, alignment: .bottomTrailing)
                .task(id: id) {
                    await development.develop(id, input, device: device, renderer: renderer, samples: samples)
                }
        }.allowsHitTesting(false)
    }
}

struct ModelingRefinement: View {
    @ObservedObject var studio: Studio
    @ObservedObject var motion: CameraMotion
    let device: VisionDevice
    @State private var radiance = Radiance()
    var body: some View {
        if studio.openingID == nil, let input = studio.renderInput, input.settings.style == .photograph,
            input.settings.section == nil, input.selection == nil, motion.pose == nil, studio.editor == nil
        {
            RefinementLayer(input: input, device: device, revision: studio.appearanceRevision, renderer: radiance)
        }
    }
}
