import AppKit
@preconcurrency import MetalKit
import QuartzCore
import SwiftUI

@MainActor enum Opening {
    private static let preference = "playSkylineAtLaunch"
    private static var started = false
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: preference) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: preference) }
    }
    static func beginIfNeeded(in studio: Studio) {
        guard !started else { return }
        started = true
        if enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            studio.openingID = UUID()
        }
    }
    static func willReopen() { started = false }
}

extension Studio {
    var canReplaySkyline: Bool {
        openingID == nil && editor == nil && walk == nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    func replaySkyline() {
        guard canReplaySkyline else { return }
        openingID = UUID()
    }
}

struct OpeningOverlay: View {
    @ObservedObject var studio: Studio
    let id: UUID
    @Environment(\.accessibilityReduceMotion) private var reducedMotion
    @State private var resources: SkylineResources?
    @State private var complete = false
    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Color(red: 0.019, green: 0.048, blue: 0.092)
            if let resources {
                FlightViewport(resources: resources, skip: { close() }) { problem in
                    if let problem {
                        close(problem)
                        return
                    }
                    complete = true
                    if !studio.busy { close() }
                }.accessibilityLabel("Skyline. A city rises into the ProCAD blueprint.")
            } else {
                ProgressView("Preparing Skyline…").controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack(spacing: 14) {
                if complete && studio.busy {
                    ProgressView("Loading model…").controlSize(.small)
                }
                Button {
                    close()
                } label: {
                    HStack(spacing: 8) {
                        Text("Skip")
                        Image(systemName: "forward.end.fill").font(.system(size: 10))
                    }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                    .padding(.vertical, 7).padding(.horizontal, 14)
                    .background(.black.opacity(0.45), in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.30), lineWidth: 0.8))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityLabel("Skip launch animation")
                .help("Skip the launch animation (Space or Esc)")
            }
            .padding(22)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onExitCommand { close() }
        .onChange(of: studio.busy) { _, busy in if !busy && complete { close() } }
        .onChange(of: studio.editor?.id) { _, editor in if editor != nil { close() } }
        .onChange(of: reducedMotion) { _, reduced in if reduced { close() } }
        .task {
            if reducedMotion {
                close()
                return
            }
            let loader = Task.detached(priority: .userInitiated) { try SkylineResources() }
            do {
                let result = try await withTaskCancellationHandler {
                    try await loader.value
                } onCancel: {
                    loader.cancel()
                }
                try Task.checkCancellation()
                if studio.openingID == id { resources = result }
            } catch is CancellationError { return } catch { close(error.localizedDescription) }
        }
    }

    private func close(_ problem: String? = nil) {
        guard studio.openingID == id else { return }
        if let problem { studio.problem = problem }
        withAnimation(reducedMotion ? nil : .easeOut(duration: complete ? 0.35 : 0.14)) { studio.openingID = nil }
    }
}

private struct FlightViewport: NSViewRepresentable {
    let resources: SkylineResources
    let skip: @MainActor () -> Void
    let done: @MainActor (String?) -> Void
    func makeNSView(context: Context) -> FlightCanvas { FlightCanvas(resources: resources, done: done) }
    func updateNSView(_ view: FlightCanvas, context: Context) {
        view.done = done
        view.onSkip = skip
    }
    static func dismantleNSView(_ view: FlightCanvas, coordinator: ()) { view.detach() }
}

@MainActor final class FlightCanvas: MTKView {
    private var renderer: SkylineRenderer?
    private var lastFrame: Double?
    private(set) var elapsed = 0.0
    private var complete = false
    var done: (@MainActor (String?) -> Void)?
    #if STUDIO_TESTS
    var presentations: [Double] = []
    #endif

    init(resources: SkylineResources, done: @escaping @MainActor (String?) -> Void) {
        self.done = done
        super.init(frame: .zero, device: resources.gpu)
        colorPixelFormat = SkylineResources.output
        framebufferOnly = true
        preferredFramesPerSecond = 60
        autoResizeDrawable = false
        isPaused = true
        do { renderer = try SkylineRenderer(resources) } catch { finish(error.localizedDescription) }
    }
    required init(coder: NSCoder) { fatalError("FlightCanvas needs launch resources.") }
    override var acceptsFirstResponder: Bool { true }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        isPaused = true
        lastFrame = nil
        super.viewWillMove(toWindow: newWindow)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification,
                object: window)
            window.makeFirstResponder(self)
        }
        visibilityChanged()
    }
    @objc private func visibilityChanged() {
        // A covering window, another Space or a minimized app can hide a
        // whole flight. Resume from the last visible frame in those cases.
        isPaused = complete || renderer == nil || window?.occlusionState.contains(.visible) != true
        if isPaused { lastFrame = nil }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 || event.keyCode == 49 {
            finishImmediately()
        } else if event.modifierFlags.contains(.command) {
            super.keyDown(with: event)
        }
    }
    override func mouseDown(with event: NSEvent) { finishImmediately() }

    private func finishImmediately() {
        guard let onSkip else { return }
        // A skip should always leave the workspace usable, even while its
        // initial regeneration is still in progress.
        self.done = nil
        complete = true
        isPaused = true
        onSkip()
    }
    var onSkip: (@MainActor () -> Void)?

    func detach() {
        NotificationCenter.default.removeObserver(
            self, name: NSWindow.didChangeOcclusionStateNotification, object: window)
        complete = true
        isPaused = true
        done = nil
        onSkip = nil
        renderer = nil
        releaseDrawables()
    }
    private func finish(_ problem: String?) {
        guard !complete else { return }
        isPaused = true
        complete = true
        DispatchQueue.main.async { [weak self] in self?.done?(problem) }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard !complete, !isPaused, let renderer, bounds.width > 0, bounds.height > 0 else { return }
        // AppKit can keep reporting .visible during the order-out fade.
        // Stop the clock immediately, before the occlusion notification.
        guard let window, window.isVisible, !window.isMiniaturized, window.occlusionState.contains(.visible) else {
            lastFrame = nil
            return
        }
        let scale = min(window.backingScaleFactor, 2130 / max(bounds.width, bounds.height))
        let size = CGSize(
            width: max(1, (bounds.width * scale).rounded()), height: max(1, (bounds.height * scale).rounded()))
        if size != drawableSize { drawableSize = size }
        guard let drawable = currentDrawable else { return }
        let now = CACurrentMediaTime()
        if let lastFrame { elapsed += min(0.1, max(0, now - lastFrame)) }
        lastFrame = now
        do {
            let command = try renderer.encode(to: drawable.texture, time: elapsed)
            #if STUDIO_TESTS
            drawable.addPresentedHandler { [weak self] value in
                let time = value.presentedTime
                if time > 0 { Task { @MainActor in self?.presentations.append(time) } }
            }
            #endif
            command.addCompletedHandler { [weak self] value in
                if let message = value.error?.localizedDescription {
                    Task { @MainActor in self?.finish(message) }
                }
            }
            command.present(drawable)
            command.commit()
            if elapsed >= Skyline.duration { finish(nil) }
        } catch { finish(error.localizedDescription) }
    }
}
