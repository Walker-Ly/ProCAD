import AppKit
@preconcurrency import MetalKit
import QuartzCore
import SwiftUI

struct WalkViewport: NSViewRepresentable {
    @ObservedObject var session: WalkSession
    func makeNSView(context: Context) -> WalkCanvas { WalkCanvas(session: session) }
    func updateNSView(_ view: WalkCanvas, context: Context) {
        view.sync(revision: session.revision)
    }
    static func dismantleNSView(_ view: WalkCanvas, coordinator: ()) { view.detach() }
}

/// Input and simulation stay tied to the active document window. A display
/// link runs only while a movement key or on-screen control is held.
@MainActor final class WalkCanvas: MTKView {
    private weak var session: WalkSession?
    private var engine: ProVision?
    private var link: CADisplayLink?
    private var lastTick = 0.0
    private var lastRevision = -1
    private var monitor: Any?
    private var down: CGPoint?
    private var previous: CGPoint?
    private var dragging = false
    private var pressure: DispatchSourceMemoryPressure?
    #if STUDIO_TESTS
    private(set) var frames = 0
    var presentations: [Double] = []
    #endif

    init(session: WalkSession) {
        self.session = session
        let device = session.device
        super.init(frame: .zero, device: device.gpu)
        isPaused = true
        enableSetNeedsDisplay = true
        autoResizeDrawable = true
        sampleCount = device.samples
        colorPixelFormat = VisionDevice.format
        depthStencilPixelFormat = VisionDevice.depthFormat
        framebufferOnly = true
        do { engine = try ProVision(device: device) } catch { report(error.localizedDescription) }
        session.motion.refresh = { [weak self] in self?.needsDisplay = true }
        session.motion.updateClock = { [weak self] in self?.updateClock() }
        let warnings = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        warnings.setEventHandler { [weak self] in
            self?.engine?.purge()
            if let actor = self?.session?.radiance { Task { await actor.purge() } }
            self?.needsDisplay = true
        }
        warnings.resume()
        pressure = warnings
        setAccessibilityLabel("Client walkthrough. Drag to look and click a surface to change its finish.")
    }
    required init(coder: NSCoder) { fatalError("WalkCanvas requires a session.") }
    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeEvents()
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(lostWindow), name: NSWindow.didResignKeyNotification, object: window)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self, let window = self.window, window.isKeyWindow, window == event.window,
                window.attachedSheet == nil, !(window.firstResponder is NSTextView), let session = self.session,
                session.panel == nil
            else { return event }
            if event.type == .flagsChanged {
                session.motion.sprint = event.modifierFlags.contains(.shift)
                return event
            }
            if !event.modifierFlags.intersection([.command, .control, .option]).isEmpty && event.type == .keyDown {
                return event
            }
            return self.handle(event) ? nil : event
        }
        window.makeFirstResponder(self)
        needsDisplay = true
    }
    @objc private func lostWindow() {
        session?.motion.halt()
        down = nil
        previous = nil
    }
    private func removeEvents() {
        link?.invalidate()
        link = nil
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        NotificationCenter.default.removeObserver(self)
    }
    func detach() {
        removeEvents()
        pressure?.cancel()
        pressure = nil
        session?.motion.detach()
        engine?.purge()
    }
    private func report(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.session?.tell(message) }
    }
    func sync(revision: Int) {
        if lastRevision != revision {
            lastRevision = revision
            needsDisplay = true
        }
    }
    private func updateClock() {
        guard let session, session.motion.inMotion, window != nil else {
            link?.invalidate()
            link = nil
            return
        }
        if link != nil { return }
        let timer = displayLink(target: self, selector: #selector(tick(_:)))
        timer.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        lastTick = CACurrentMediaTime()
        link = timer
        timer.add(to: .main, forMode: .common)
    }
    @objc private func tick(_ sender: CADisplayLink) {
        guard let session else {
            removeEvents()
            return
        }
        let now = CACurrentMediaTime()
        session.step(seconds: now - lastTick)
        lastTick = now
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let engine, let session, bounds.width > 0, bounds.height > 0, let pass = currentRenderPassDescriptor,
            let drawable = currentDrawable
        else { return }
        #if STUDIO_TESTS
        drawable.addPresentedHandler { [weak self] drawable in
            let t = drawable.presentedTime
            if t > 0 { Task { @MainActor in self?.presentations.append(t) } }
        }
        #endif
        do {
            _ = try engine.render(session.renderInput, pass: pass, size: bounds.size, drawable: drawable) {
                [weak self] error in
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
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        down = point(event)
        previous = down
        dragging = false
    }
    override func mouseDragged(with event: NSEvent) {
        guard let down, let previous else { return }
        let next = point(event)
        if !dragging && hypot(next.x - down.x, next.y - down.y) < 2 { return }
        dragging = true
        session?.look(dx: next.x - previous.x, dy: next.y - previous.y)
        self.previous = next
    }
    override func mouseUp(with event: NSEvent) {
        if !dragging && down != nil {
            if event.clickCount >= 2 {
                session?.walkToFloor(point(event), size: bounds.size)
            } else {
                session?.pick(point(event), size: bounds.size)
            }
        }
        down = nil
        previous = nil
    }
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            if let session { session.setFOV(session.motion.pose.fieldOfView - event.scrollingDeltaY * 0.2) }
            return
        }
        let gain = event.hasPreciseScrollingDeltas ? 7.0 : 92.0
        session?.scroll(max(-550, min(550, event.scrollingDeltaY * gain)))
    }
    override func magnify(with event: NSEvent) {
        if let session { session.setFOV(session.motion.pose.fieldOfView - event.magnification * 35) }
    }
    override func keyDown(with event: NSEvent) { if !handle(event) { super.keyDown(with: event) } }
    override func keyUp(with event: NSEvent) { if !handle(event) { super.keyUp(with: event) } }

    @discardableResult
    func handle(_ event: NSEvent) -> Bool {
        guard let session, session.panel == nil else { return false }
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let pressed = event.type == .keyDown
        let control: WalkControl?
        switch event.keyCode {
        case 123: control = .turnLeft
        case 124: control = .turnRight
        case 125: control = .backward
        case 126: control = .forward
        default:
            switch key {
            case "w": control = .forward
            case "s": control = .backward
            case "a": control = .left
            case "d": control = .right
            case "q": control = .lookDown
            case "e": control = .lookUp
            default: control = nil
            }
        }
        if let control {
            if !event.isARepeat {
                session.motion.sprint = event.modifierFlags.contains(.shift)
                session.motion.set(control, down: pressed)
            }
            return true
        }
        guard pressed, !event.isARepeat else { return false }
        if event.keyCode == 53 {
            if !session.motion.route.isEmpty || session.motion.tour != nil {
                session.motion.stopRoute()
            } else {
                session.close()
            }
            return true
        }
        switch key {
        case " ": session.show(!session.showingA)
        case "h": session.showPalette.toggle()
        case "m": session.showMap.toggle()
        case "r": session.jump(level: session.plan.level)
        case "p": session.panel = .snapshot
        case "c": session.panel = .cost
        default: return false
        }
        return true
    }
}
