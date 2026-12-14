import AppKit
import SwiftUI
import os

#if !STUDIO_TESTS
@main
struct ProCADApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = ProDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

#endif
@MainActor
final class ProDelegate: NSObject, NSApplicationDelegate {
    private var studio: Studio? { (NSDocumentController.shared.currentDocument as? ProDocument)?.studio }
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            main.addItem(item)
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }
        func item(
            _ menu: NSMenu, _ title: String, _ selector: Selector, _ key: String = "",
            _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil
        ) {
            let entry = menu.addItem(withTitle: title, action: selector, keyEquivalent: key)
            entry.target = target
            entry.keyEquivalentModifierMask = modifiers
        }
        let app = submenu("ProCAD")
        item(app, "About ProCAD", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        app.addItem(.separator())
        item(app, "Hide ProCAD", #selector(NSApplication.hide(_:)), "h")
        item(app, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        item(app, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        app.addItem(.separator())
        item(app, "Quit ProCAD", #selector(NSApplication.terminate(_:)), "q")

        let file = submenu("File")
        let controller = NSDocumentController.shared
        item(file, "New Project…", #selector(newProject), target: self)
        item(file, "New Model", #selector(NSDocumentController.newDocument(_:)), "n", target: controller)
        item(file, "New Blueprint", #selector(newBlueprint), "n", [.command, .option], target: self)
        item(file, "New Building", #selector(newSite), "n", [.command, .shift], target: self)
        item(file, "Open…", #selector(NSDocumentController.openDocument(_:)), "o", target: controller)
        item(file, "Examples…", #selector(examples), target: self)
        item(file, "Recover Model…", #selector(recover), target: self)
        file.addItem(.separator())
        item(file, "Import STEP or STL Prism…", #selector(importCAD), "i", [.command, .shift], target: self)
        item(file, "Import Construction Plan…", #selector(importPlan), "i", target: self)
        item(file, "Export CAD…", #selector(export), "e", target: self)
        item(file, "Publish Drawings…", #selector(plot), "p", target: self)
        item(file, "Capture Photo…", #selector(photo), "p", [.command, .shift], target: self)
        file.addItem(.separator())
        item(file, "Close", #selector(NSWindow.performClose(_:)), "w")
        item(file, "Save", #selector(NSDocument.save(_:)), "s")
        item(file, "Save As…", #selector(NSDocument.saveAs(_:)), "s", [.command, .shift])
        item(file, "Revert to Saved", #selector(NSDocument.revertToSaved(_:)))

        let edit = submenu("Edit")
        item(edit, "Undo", Selector(("undo:")), "z")
        item(edit, "Redo", Selector(("redo:")), "z", [.command, .shift])
        edit.addItem(.separator())
        item(edit, "Cut", #selector(NSText.cut(_:)), "x")
        item(edit, "Copy", #selector(NSText.copy(_:)), "c")
        item(edit, "Paste", #selector(NSText.paste(_:)), "v")
        item(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
        edit.addItem(.separator())
        item(edit, "Duplicate Body", #selector(duplicate), "d", target: self)
        item(edit, "Delete Body", #selector(remove), "\u{8}", [], target: self)

        let model = submenu("Model")
        for op in Operation.allCases {
            let action = model.addItem(withTitle: op.title, action: #selector(make(_:)), keyEquivalent: "")
            action.tag = Int(op.rawValue)
            action.target = self
        }
        item(model, "Circular Bore…", #selector(bore), target: self)
        let review = submenu("Review")
        item(review, "Client Walkthrough", #selector(walkthrough), "t", [.command, .shift], target: self)
        item(review, "Material Visualizer…", #selector(visualize), "l", [.command, .shift], target: self)
        item(review, "Room Areas & Flooring…", #selector(rooms), target: self)
        item(review, "Check Interferences…", #selector(checkInterferences), target: self)
        item(review, "Plan Stock Cuts…", #selector(cuts), target: self)
        item(review, "Opening Schedule…", #selector(schedule), target: self)
        item(review, "Quantity Takeoff…", #selector(takeoff), target: self)
        item(review, "2D Drawings & Blueprints", #selector(drawings), "b", [.command, .shift], target: self)
        let view = submenu("View")
        item(view, "Live 2D + 3D", #selector(liveBlueprint), "b", [.command, .option], target: self)
        for (i, mode) in WorkspaceMode.allCases.enumerated() {
            let action = view.addItem(
                withTitle: mode.rawValue + " Workspace", action: #selector(workspace(_:)), keyEquivalent: "")
            action.target = self
            action.tag = i
        }
        view.addItem(.separator())
        item(view, "Fit Model", #selector(fit), "f", [], target: self)
        item(view, "Toggle Grid", #selector(grid), "g", [], target: self)
        item(view, "Measure Vertices", #selector(measure), "m", [], target: self)
        for (i, angle) in Angle.allCases.enumerated() {
            let action = view.addItem(
                withTitle: angle.rawValue, action: #selector(orient(_:)), keyEquivalent: String(i + 1))
            action.tag = i
            action.target = self
        }
        let window = submenu("Window")
        item(window, "Welcome to ProCAD", #selector(welcomeScreen), target: self)
        window.addItem(.separator())
        item(window, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        item(window, "Zoom", #selector(NSWindow.performZoom(_:)))
        item(window, "Bring All to Front", #selector(NSApplication.arrangeInFront(_:)))
        let help = submenu("Help")
        item(help, "ProCAD Field Guide…", #selector(guide), "/", [.command, .shift], target: self)
        item(help, "Search ProCAD Commands…", #selector(commands), "k", target: self)
        item(help, "Replay Skyline", #selector(replayOpening), target: self)
        item(help, "Play Skyline at Launch", #selector(toggleOpening), target: self)
        help.addItem(.separator())
        item(help, "Examples…", #selector(examples), target: self)
        NSApp.helpMenu = help
        NSApp.windowsMenu = window
        NSApp.mainMenu = main
    }
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        NSDocumentController.shared.documents.isEmpty
    }
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        // A launch from Finder already has an asynchronous document read.
        if NSDocumentController.shared.documents.isEmpty { Welcome.shared.show(atLaunch: true) }
        return true
    }
    @objc func welcomeScreen() { Welcome.shared.show() }
    func applicationDidFinishLaunching(_ notification: Notification) { NSApp.activate() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag && NSDocumentController.shared.documents.isEmpty {
            Opening.willReopen()
            _ = applicationOpenUntitledFile(sender)
            return false
        }
        return true
    }
    @objc func examples() { Welcome.shared.showExamples() }
    @objc func workspace(_ sender: NSMenuItem) {
        guard WorkspaceMode.allCases.indices.contains(sender.tag) else { return }
        studio?.mode = WorkspaceMode.allCases[sender.tag]
    }
    @objc func newSite() { ProDocument.present(Project(name: "Untitled building", building: Building())) }
    @objc func newProject() { TemplateChooser.shared.show() }
    @objc func newBlueprint() { ProDocument.present(.blueprint()) }
    @objc func liveBlueprint() { studio?.togglePlan() }
    @objc func importCAD() { ensureStudio()?.importCAD() }
    @objc func importPlan() {
        if Welcome.shared.window?.isKeyWindow == true {
            Welcome.shared.importPlan()
        } else {
            ensureStudio()?.importPlan()
        }
    }
    @objc func recover() { ensureStudio()?.editor = .recovery }
    private func ensureStudio() -> Studio? {
        if studio == nil { NSDocumentController.shared.newDocument(nil) }
        return studio
    }
    @objc func bore() { if let f = studio?.selected { studio?.editor = .bore(f) } }
    @objc func walkthrough() {
        if let walk = studio?.walk { walk.close() } else { studio?.beginWalk() }
    }
    @objc func visualize() { studio?.editor = .lookbook }
    @objc func checkInterferences() { studio?.editor = .review(.coordination) }
    @objc func rooms() { studio?.editor = .review(.rooms) }
    @objc func cuts() { studio?.editor = .review(.cuts) }
    @objc func schedule() { studio?.editor = .review(.schedule) }
    @objc func takeoff() { studio?.editor = .takeoff }
    @objc func plot() { studio?.editor = .sheet }
    @objc func drawings() { studio?.mode = .drawings }
    @objc func commands() { studio?.editor = .commands }
    @objc func guide() { ensureStudio()?.editor = .guide }
    @objc func replayOpening() { studio?.replaySkyline() }
    @objc func toggleOpening() { Opening.enabled.toggle() }
    @objc func export() { studio?.editor = .export }
    @objc func photo() { studio?.editor = .photo }
    @objc func duplicate() { studio?.duplicate() }
    @objc func remove() { studio?.remove() }
    @objc func make(_ sender: NSMenuItem) { if let op = Operation(rawValue: UInt32(sender.tag)) { studio?.create(op) } }
    @objc func fit() { studio?.fit() }
    @objc func grid() { studio?.settings.grid.toggle() }
    @objc func measure() { if let studio { studio.setMeasure(!studio.measuring) } }
    @objc func orient(_ sender: NSMenuItem) { studio?.angle(Angle.allCases[sender.tag]) }
}

extension ProDelegate: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(welcomeScreen) { return true }
        if item.action == #selector(toggleOpening) {
            item.state = Opening.enabled ? .on : .off
            return true
        }
        if item.action == #selector(replayOpening) { return studio?.canReplaySkyline == true }
        if studio?.openingID != nil { return false }
        if studio?.mode == .drawings, item.keyEquivalentModifierMask.isEmpty,
            [#selector(fit), #selector(grid), #selector(measure), #selector(remove), #selector(orient(_:))].contains(
                item.action ?? #selector(fit))
        {
            return false
        }
        if let walk = studio?.walk {
            return item.action == #selector(walkthrough) && walk.panel == nil
        }
        if [
            #selector(examples),
            #selector(newProject), #selector(newSite), #selector(newBlueprint), #selector(importCAD),
            #selector(importPlan), #selector(recover),
        ].contains(item.action ?? #selector(examples)) {
            return true
        }
        guard let studio, !studio.busy, studio.editor == nil else { return false }
        if NSApp.keyWindow?.firstResponder is NSTextView && item.keyEquivalentModifierMask.isEmpty { return false }
        switch item.action {
        case #selector(walkthrough): return studio.canWalk
        case #selector(bore):
            return studio.selected?.operation == .block && studio.body?.orthogonal == 1
                && studio.selected?.component == nil
        case #selector(duplicate): return studio.selected?.operation.isBoolean == false
        case #selector(remove): return studio.selected != nil
        case #selector(visualize): return studio.device != nil && !studio.project.features.isEmpty
        case #selector(export), #selector(photo): return studio.project.visibleCount > 0
        default: return true
        }
    }
}

@objc(ProCADDocument)
final class ProDocument: FolioDocumentBase {
    // OSAllocatedUnfairLock protects only the copy-on-write snapshot swap.
    // JSON encoding, checksumming and disk access never hold this lock.
    private nonisolated let published = OSAllocatedUnfairLock<Project?>(initialState: nil)
    private nonisolated let incoming = OSAllocatedUnfairLock<Revision?>(initialState: nil)
    private var initial = Project()
    private var loaded: KernelScene?
    private(set) var studio: Studio?
    // AppKit may create the document on its read queue. The initializer
    // only builds value storage and locks. MainActor owns every UI action.
    nonisolated override init() { super.init() }
    nonisolated override class var autosavesInPlace: Bool { true }
    nonisolated override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool {
        typeName == Folio.typeID
    }

    @discardableResult
    static func present(_ project: Project, scene: KernelScene? = nil, edited: Bool = false, walkAfter: Bool = false)
        -> ProDocument
    {
        let doc = ProDocument()
        doc.fileType = Folio.typeID
        doc.initial = project
        doc.loaded = scene
        NSDocumentController.shared.addDocument(doc)
        doc.makeWindowControllers()
        doc.showWindows()
        if walkAfter { doc.studio?.beginWalk() }
        if edited {
            doc.updateChangeCount(.changeDone)
            doc.studio?.notifyChange()
        }
        return doc
    }
    func publish(_ project: Project) { published.withLock { $0 = project } }
    override func canAsynchronouslyWrite(
        to url: URL, ofType typeName: String,
        for saveOperation: NSDocument.SaveOperationType
    ) -> Bool { true }
    nonisolated override func write(to url: URL, ofType typeName: String) throws {
        guard let project = published.withLock({ $0 }) else { throw CADFailure("Model is still loading.") }
        // AppKit manages safe replacement and save-operation change counts.
        unblockUserInteraction()
        try Folio.encode(project).write(to: url, options: .atomic)
    }
    nonisolated override func read(from url: URL, ofType typeName: String) throws {
        try read(from: Folio.read(url), ofType: typeName)
    }
    nonisolated override func read(from data: Data, ofType typeName: String) throws {
        let project = try Folio.decode(data)
        let revision = Revision(project: project, scene: try KernelScene.evaluate(project))
        incoming.withLock { $0 = revision }
        Task { @MainActor [weak self] in self?.acceptRead() }
    }
    private func acceptRead() {
        guard let studio,
            let value = incoming.withLock({ pending -> Revision? in
                defer { pending = nil }
                return pending
            })
        else { return }
        studio.start(value.project, loaded: value.scene)
        undoManager?.removeAllActions()
    }
    override func data(ofType typeName: String) throws -> Data {
        guard let studio, studio.scene != nil else { throw CADFailure("Wait for the initial model to finish loading.") }
        return try Folio.encode(studio.project)
    }
    override func makeWindowControllers() {
        TemplateChooser.shared.dismissForDocument()
        Welcome.shared.dismiss()
        let model = Studio()
        model.document = self
        Opening.beginIfNeeded(in: model)
        studio = model
        if incoming.withLock({ $0 != nil }) { acceptRead() } else { model.start(initial, loaded: loaded) }
        loaded = nil
        initial = Project()
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let size = CGSize(width: min(1580, screen.width * 0.94), height: min(1020, screen.height * 0.92))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(srgbRed: 0.072, green: 0.083, blue: 0.106, alpha: 1)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 1040, height: 680)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ContentView(studio: model).preferredColorScheme(.dark))
        window.center()
        let controller = NSWindowController(window: window)
        addWindowController(controller)
        window.makeFirstResponder(nil)
    }
    override func close() {
        studio?.close()
        super.close()
    }
}
