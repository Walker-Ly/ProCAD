import AppKit
import Combine
@preconcurrency import MetalKit
import SwiftUI

/// High-frequency camera changes invalidate the viewport and its overlay
/// only. The browser and inspector receive the final pose on gesture end.
@MainActor final class CameraMotion: ObservableObject {
    @Published var pose: Camera?
}

struct Viewport: NSViewRepresentable {
    @ObservedObject var studio: Studio
    let device: VisionDevice
    var preview: PlanPreview?
    func makeNSView(context: Context) -> MetalCanvas { MetalCanvas(studio: studio, vision: device) }
    func updateNSView(_ view: MetalCanvas, context: Context) {
        view.preview = preview
        view.needsDisplay = true
    }
    static func dismantleNSView(_ view: MetalCanvas, coordinator: ()) { view.detach() }
}

@MainActor
final class MetalCanvas: MTKView {
    private weak var studio: Studio?
    private var previewUpdates: AnyCancellable?
    weak var preview: PlanPreview? {
        didSet {
            if preview !== oldValue {
                previewUpdates = preview?.$display.sink { [weak self] _ in self?.needsDisplay = true }
            }
        }
    }
    func detach() {
        settle?.cancel()
        pressure?.cancel()
        studio?.motion.pose = nil
        studio = nil
        preview = nil
    }
    private var renderer: ProVision?
    private var down: CGPoint?
    private var last: CGPoint?
    private var dragged = false
    private var interactive = false
    private var settle: Task<Void, Never>?
    private var pressure: DispatchSourceMemoryPressure?
    private var lastSize = CGSize.zero
    private var failure: String?
    #if STUDIO_TESTS
    private(set) var frames = 0
    private(set) var renderedCount = 0
    var presentations: [Double] = []
    #endif

    init(studio: Studio, vision: VisionDevice) {
        self.studio = studio
        super.init(frame: .zero, device: vision.gpu)
        isPaused = true
        enableSetNeedsDisplay = true
        colorPixelFormat = VisionDevice.format
        depthStencilPixelFormat = VisionDevice.depthFormat
        sampleCount = vision.samples
        framebufferOnly = true
        autoResizeDrawable = true
        clearDepth = 1
        preferredFramesPerSecond = 60
        do { renderer = try ProVision(device: vision) } catch { report(error.localizedDescription) }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            self?.renderer?.purge()
            self?.needsDisplay = true
        }
        source.resume()
        pressure = source
        setAccessibilityLabel("ProVision modeling viewport")
    }
    required init(coder: NSCoder) { fatalError("MetalCanvas is created programmatically.") }
    override var acceptsFirstResponder: Bool { true }
    override func layout() {
        super.layout()
        if lastSize != bounds.size {
            lastSize = bounds.size
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                studio?.setViewport(bounds.size)
            }
        }
    }
    private func report(_ text: String) {
        guard failure != text else { return }
        failure = text
        DispatchQueue.main.async { [weak self] in self?.studio?.problem = text }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let renderer, let studio, var input = preview?.input(for: studio) ?? studio.renderInput,
            bounds.width > 0, bounds.height > 0,
            let pass = currentRenderPassDescriptor, let drawable = currentDrawable
        else { return }
        #if STUDIO_TESTS
        drawable.addPresentedHandler { [weak self] drawable in
            let when = drawable.presentedTime
            if when > 0 { Task { @MainActor in self?.presentations.append(when) } }
        }
        #endif
        input.interactive = interactive || input.interactive
        if let camera = studio.motion.pose { input.settings.camera = camera }
        #if STUDIO_TESTS
        renderedCount = input.scene.bodies.count
        #endif
        do {
            _ = try renderer.render(input, pass: pass, size: bounds.size, drawable: drawable) { [weak self] error in
                if let error {
                    Task { @MainActor in self?.report(error) }
                    return
                }
                #if STUDIO_TESTS
                Task { @MainActor in self?.frames += 1 }
                #endif
            }
        } catch { report(error.localizedDescription) }
    }
    private func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
    }
    private func moveCamera(_ change: (inout Camera) -> Void) {
        guard let studio else { return }
        if preview != nil && studio.trackPlan { studio.trackPlan = false }
        var camera = studio.motion.pose ?? studio.settings.camera
        change(&camera)
        studio.motion.pose = camera
        moving()
    }
    private func endMotion() {
        interactive = false
        if let studio, let pose = studio.motion.pose {
            studio.settings.camera = pose
        }
        needsDisplay = true
    }
    private func moving() {
        interactive = true
        needsDisplay = true
        settle?.cancel()
        settle = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(135)) } catch { return }
            self?.endMotion()
        }
    }
    override func mouseDown(with event: NSEvent) {
        preview?.clear()
        window?.makeFirstResponder(self)
        down = point(event)
        last = down
        dragged = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let down, let last, studio != nil else { return }
        let p = point(event)
        if !dragged && hypot(p.x - down.x, p.y - down.y) < 2.5 { return }
        dragged = true
        let dx = p.x - last.x
        let dy = p.y - last.y
        if event.buttonNumber != 0 || event.modifierFlags.contains(.shift) {
            moveCamera { $0.pan(dx: dx, dy: dy, height: bounds.height) }
        } else {
            moveCamera { $0.orbit(dx: dx, dy: dy) }
        }
        self.last = p
    }
    override func mouseUp(with event: NSEvent) {
        endMotion()
        if !dragged && event.buttonNumber == 0 {
            studio?.select(at: point(event), size: bounds.size)
            if event.clickCount == 2 { studio?.fit(only: studio?.selection?.id) }
        }
        last = nil
        down = nil
        interactive = false
        needsDisplay = true
    }
    override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func rightMouseUp(with event: NSEvent) { mouseUp(with: event) }
    override func otherMouseDown(with event: NSEvent) { mouseDown(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseDragged(with: event) }
    override func otherMouseUp(with event: NSEvent) { mouseUp(with: event) }
    override func scrollWheel(with event: NSEvent) {
        let rate = event.hasPreciseScrollingDeltas ? 0.007 : 0.085
        moveCamera { $0.zoom(factor: exp(-event.scrollingDeltaY * rate), anchor: point(event), size: bounds.size) }
    }
    override func magnify(with event: NSEvent) {
        moveCamera { $0.zoom(factor: exp(-event.magnification), anchor: point(event), size: bounds.size) }
    }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            studio?.selection = nil
            studio?.setMeasure(false)
            studio?.problem = nil
        } else if event.keyCode == 51 || event.keyCode == 117 {
            studio?.remove()
        } else {
            super.keyDown(with: event)
        }
    }
}
