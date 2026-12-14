import AppKit
import QuartzCore
import simd

extension NativeTests {
    @MainActor static func waitFor(_ label: String, _ test: () -> Bool) async throws {
        for _ in 0..<500 {
            if test() { return }
            try await Task.sleep(for: .milliseconds(15))
        }
        throw CADFailure("Timed out waiting for \(label).")
    }
    @MainActor static func testBlueprint() async throws {
        func find<T: NSView>(_ type: T.Type, in parent: NSView) -> T? {
            if let found = parent as? T { return found }
            for view in parent.subviews { if let found = find(type, in: view) { return found } }
            return nil
        }
        Opening.willReopen()
        let delegate = ProDelegate()
        let before = NSDocumentController.shared.documents.count
        try check(delegate.applicationOpenUntitledFile(NSApp), "Open welcome")
        guard let start = Welcome.shared.window, let root = start.contentView else {
            throw CADFailure("No welcome window")
        }
        defer { Welcome.shared.dismiss() }
        try check(start.appearance?.name == .darkAqua, "Welcome is not dark")
        try check(before == NSDocumentController.shared.documents.count, "Welcome created a stray document")
        if Opening.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            try await waitFor("Skyline in the welcome window") { find(FlightCanvas.self, in: root) != nil }
            guard let canvas = find(FlightCanvas.self, in: root) else { throw CADFailure("No Skyline view") }
            canvas.keyDown(
                with: NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: start.windowNumber,
                    context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49)!)
        }
        try await waitFor("welcome after animation") {
            find(FlightCanvas.self, in: root) == nil && start.frame.width < 510
        }
        try await Task.sleep(for: .milliseconds(550))
        try snapshot(start, "welcome")
        var blank = Project.blueprint()
        blank.name = "Garden Studio"
        blank.drawings?.author = "ProCAD"
        blank.drawings?.job = "GS-001"
        let doc = ProDocument.present(blank)
        defer {
            doc.updateChangeCount(.changeCleared)
            doc.close()
        }
        guard let studio = doc.studio, let window = doc.windowControllers.first?.window, let host = window.contentView
        else {
            throw CADFailure("No blueprint window")
        }
        try check(Welcome.shared.window == nil && studio.openingID == nil, "Welcome did not hand off to the editor")
        try await stable(studio)
        try await waitFor("split views") {
            find(DrawingBoard.self, in: host)?.draft.plate != nil && find(MetalCanvas.self, in: host) != nil
        }
        guard let board = find(DrawingBoard.self, in: host), let metal = find(MetalCanvas.self, in: host) else {
            throw CADFailure("Missing plan or live model")
        }
        let draft = board.draft
        try check(draft.live && draft.kind == .floor && studio.project.features.isEmpty, "New blueprint must be blank")
        try check(board.bounds.width > 350 && metal.bounds.width > 350, "Split view is too narrow")
        try check(
            board.convert(board.bounds, to: host).maxX <= metal.convert(metal.bounds, to: host).minX, "Views overlap")
        func settle(_ label: String) async throws {
            try await waitFor(label) { !studio.busy && !draft.working && draft.plate != nil }
            if let issue = studio.problem { throw CADFailure(issue) }
            try await Task.sleep(for: .milliseconds(80))
        }
        func event(_ type: NSEvent.EventType, _ point: Point2) throws {
            let position = board.screen(point)
            try check(board.bounds.contains(position), "Test input outside plan at \(point)")
            let e = NSEvent.mouseEvent(
                with: type, location: board.convert(position, to: nil), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 1,
                clickCount: 1, pressure: 1)!
            switch type {
            case .leftMouseDown: board.mouseDown(with: e)
            case .leftMouseDragged: board.mouseDragged(with: e)
            case .leftMouseUp: board.mouseUp(with: e)
            default: board.mouseMoved(with: e)
            }
        }
        func click(_ p: Point2) throws {
            try event(.leftMouseDown, p)
            try event(.leftMouseUp, p)
        }
        func place(_ tool: DraftTool, _ p: Point2) async throws {
            draft.activate(tool)
            try await settle(tool.title)
            try click(p)
            try await settle(tool.title)
        }
        try await settle("blank grid")
        try snapshot(window, "blueprint-empty")
        let reference = board.screen(.zero)
        let a = Point2(-3600, -2400)
        let b = Point2(3600, 2400)
        draft.activate(.room)
        try event(.leftMouseDown, a)
        let startTime = CACurrentMediaTime()
        try event(.leftMouseDragged, b)
        try await waitFor("evaluated room before mouse-up") {
            draft.preview.display != nil || draft.preview.warning != nil
        }
        try check(draft.preview.display?.scene.bodies.count == 5, draft.preview.warning ?? "Invalid room preview")
        try await waitFor("live room draw before mouse-up") { metal.renderedCount == 5 }
        print("Live room preview submitted after \(((CACurrentMediaTime()-startTime)*1000).display(1)) ms")
        try check(
            studio.project.features.isEmpty && studio.undoManager?.canUndo != true, "Preview modified the document")
        try event(.leftMouseUp, b)
        try await settle("room commit")
        try check(studio.project.features.count == 5 && draft.linework?.rooms.count == 1, "Room and floor")
        try check(board.screen(.zero) == reference, "Board recentered between placements")
        draft.snap = false
        try await place(.opening(.door), Point2(-2000, -2350))
        try await place(.opening(.window), Point2(1100, -2300))
        try await place(.opening(.window), Point2(3600, 0))
        try check(
            draft.linework?.openings.count == 3 && studio.project.features.count == 8,
            "Openings and infill. Found \(draft.linework?.openings.count ?? -1) openings and \(studio.project.features.count) parts"
        )
        try click(Point2(3600, 0))
        try check(studio.problem != nil && studio.project.features.count == 8, "Overlapping window accepted")
        draft.cancel()
        studio.undoManager?.undo()
        try await settle("undo window")
        try check(studio.project.features.count == 7, "Window undo must remove pane and hole")
        studio.undoManager?.redo()
        try await settle("redo window")
        try await place(.fixture(.sofa), Point2(0, 1500))
        let seatID = studio.selection!.id
        draft.cancel()
        draft.turnSelected()
        try await settle("turn sofa")
        draft.activate(.move(seatID))
        try click(Point2(-2600, 800))
        try await settle("move sofa")
        try check(studio.project[seatID]?.rotation == 90, "Furniture rotation")
        try await place(.fixture(.dining), Point2(1300, 300))
        try await place(.fixture(.chair), Point2(1100, 1200))
        try await place(.fixture(.chair), Point2(1850, 1200))
        try await place(.plant(.tree), Point2(-5400, 500))
        try await place(.plant(.shrub), Point2(4900, -800))
        draft.activate(.surface(.paving))
        for p in [Point2(-2700, -4400), Point2(-1300, -4400), Point2(-1300, -2400), Point2(-2700, -2400)] {
            try click(p)
        }
        draft.closeSurface()
        try await settle("paving")
        draft.activate(.wall)
        try click(Point2(0, 2250))
        try click(Point2(0, -300))
        try await settle("wall run")
        try check(draft.pending.count == 1, "Connected wall placement failed")
        try click(Point2(-800, -300))
        try await settle("second wall")
        draft.cancel()
        draft.activate(.mark(.dimension))
        draft.grid = 0
        draft.offset = -20
        try click(Point2(-3450, -300))
        try click(Point2(-800, -300))
        draft.cancel()
        draft.grid = 100
        draft.snap = true
        studio.selection = nil
        if let room = draft.linework?.rooms.first, let level = draft.level {
            var book = draft.book
            book.label(room, on: level.id, name: "Studio", at: Point2(1570, -1300))
            draft.applyBook(book, label: "Place room name")
        }
        draft.updatePage("Set sheet title") { $0.subtitle = "Garden studio and planting" }
        try await settle("drawing")
        try check(
            draft.page.annotations.count == 1 && draft.linework?.plants.count == 2
                && draft.linework?.openings.count == 3, "Combined plan")
        try check(
            draft.linework?.wallBounds.map { $0.hi - $0.lo } == Point2(7200, 4800),
            "A tree or path changed the building dimensions")
        try await waitFor("final model frames") {
            metal.frames > 0 && metal.renderedCount == studio.project.features.count
        }
        try await Task.sleep(for: .milliseconds(250))
        let saved = try Folio.encode(studio.project)
        let copy = try Folio.decode(saved)
        try check(copy == studio.project && copy.drawings?.liveBlueprint == true, "Blueprint round trip")
        let reopened = try ProDocument(type: Folio.typeID)
        try reopened.read(from: saved, ofType: Folio.typeID)
        reopened.makeWindowControllers()
        try check(
            reopened.studio?.mode == .drawings && reopened.studio?.splitPlan == true
                && reopened.studio?.project == copy, "Restored blueprint lost the split workspace")
        reopened.close()
        try saved.write(to: URL(fileURLWithPath: ".build/Live Blueprint.procad"))
        try Bluebook.pdf(copy, scene: studio.scene!, book: draft.book, pages: [draft.page], token: CancelToken()).write(
            to: URL(fileURLWithPath: ".build/Live Blueprint.pdf"))
        try captureSplit(window: window, studio: studio, metal: metal, name: "live-blueprint")
        window.setContentSize(CGSize(width: 1050, height: 692))
        try await Task.sleep(for: .milliseconds(330))
        try check(board.bounds.width > 300 && metal.bounds.width > 300, "Compact split did not fit")
        try captureSplit(window: window, studio: studio, metal: metal, name: "live-compact")
        studio.togglePlan()
        try await Task.sleep(for: .milliseconds(300))
        try check(find(MetalCanvas.self, in: host) == nil && !studio.splitPlan, "Sheet toggle")
        studio.togglePlan()
        try await waitFor("restoring live preview") { find(MetalCanvas.self, in: host) != nil }
        print("Welcome, blank live plan, native drawing events, model preview, placement, undo and publication passed")
    }

    @MainActor static func testTemplates() async throws {
        let delegate = ProDelegate()
        NSApp.activate()
        Welcome.shared.show()
        try await Task.sleep(for: .milliseconds(200))
        let chooser = TemplateChooser.shared
        let originalDocs = Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init))
        func tap(_ w: NSWindow, _ x: Double, _ fromTop: Double, clicks: Int = 1) throws {
            if !NSApp.isActive { NSApp.activate() }
            w.makeKeyAndOrderFront(nil)
            let position = NSPoint(x: x, y: w.frame.height - fromTop)
            let now = ProcessInfo.processInfo.systemUptime
            for index in 1...clicks {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard
                        let event = NSEvent.mouseEvent(
                            with: type, location: position, modifierFlags: [],
                            timestamp: now + Double(index - 1) * 0.08 + (type == .leftMouseUp ? 0.01 : 0),
                            windowNumber: w.windowNumber, context: nil, eventNumber: 10 + index, clickCount: index,
                            pressure: 1)
                    else { throw CADFailure("Cannot create a template test event") }
                    if fromTop == 167 { w.sendEvent(event) } else { NSApp.postEvent(event, atStart: false) }
                }
            }
        }
        guard let home = Welcome.shared.window else { throw CADFailure("Missing welcome window") }
        try tap(home, 309, 265)
        try await waitFor("New Project button") { chooser.window != nil }
        guard let panel = chooser.window else { throw CADFailure("No New Project chooser") }
        try check(
            panel.appearance?.name == .darkAqua && Welcome.shared.window?.isVisible == false, "Dark template handoff")
        try await Task.sleep(for: .milliseconds(280))
        try snapshot(panel, "templates")
        try check(chooser.matches.count == 5 && chooser.selection == .blueprint, "Five project templates")
        try tap(panel, 425, 167)
        try await waitFor("selection of Exterior") { chooser.selection == .exterior }
        try await Task.sleep(for: .milliseconds(100))
        let left = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
            context: nil, characters: "\u{F702}", charactersIgnoringModifiers: "\u{F702}", isARepeat: false,
            keyCode: 123)!
        panel.sendEvent(left)
        try await waitFor("left arrow in template grid") { chooser.selection == .interior }
        chooser.filter = "landscape"
        try check(chooser.matches == [.landscape] && chooser.selection == .landscape, "Filter template list")
        chooser.filter = "unavailable"
        try check(!chooser.valid && chooser.create() == nil, "No implicit project when search is empty")
        try tap(panel, 687, 441)
        try await waitFor("Cancel button") { chooser.window == nil }
        try check(
            Welcome.shared.window?.isVisible == true && chooser.window == nil
                && Set(NSDocumentController.shared.documents.map(ObjectIdentifier.init)) == originalDocs,
            "Template cancel")
        for choice in ProjectTemplate.allCases {
            chooser.show()
            guard let panel = chooser.window else { throw CADFailure("No template window") }
            chooser.selection = choice
            chooser.name = choice.title + " study"
            if choice == .interior {
                try await Task.sleep(for: .milliseconds(260))
                try snapshot(panel, "template-interior")
            }
            try await Task.sleep(for: .milliseconds(160))
            try tap(panel, 778, 441)
            try await waitFor("Create button") { chooser.window == nil }
            guard
                let created = NSDocumentController.shared.documents.first(where: {
                    !originalDocs.contains(ObjectIdentifier($0))
                }) as? ProDocument,
                let fresh = created.studio
            else {
                throw CADFailure("Template creation failed")
            }
            try await stable(fresh)
            try check(
                fresh.mode == WorkspaceMode(template: choice) && fresh.problem == nil
                    && fresh.project.name == choice.title + " study"
                    && fresh.scene?.bodies.count == fresh.project.features.count && Welcome.shared.window == nil
                    && chooser.window == nil, "Wrong template workspace or window state")
            if choice == .blueprint {
                try check(fresh.splitPlan && fresh.project.features.isEmpty, "Blueprint must be blank")
            } else if let input = fresh.renderInput, let gpu = fresh.device {
                let frame = try ProVision(device: gpu).photo(input, width: 900, height: 640)
                let rep = NSBitmapImageRep(cgImage: frame)
                try rep.representation(using: .png, properties: [:])!.write(
                    to: URL(fileURLWithPath: ".build/start-" + choice.rawValue + ".png"))
            }
            created.close()
        }
        delegate.newProject()
        try await Task.sleep(for: .milliseconds(200))
        guard let second = chooser.window else { throw CADFailure("File menu did not show templates") }
        try tap(second, 749, 167, clicks: 2)
        try await waitFor("double-click creation") { chooser.window == nil }
        let opened = NSDocumentController.shared.documents.filter { !originalDocs.contains(ObjectIdentifier($0)) }
        guard opened.count == 1, let part = (opened[0] as? ProDocument)?.studio else {
            throw CADFailure("Expected one mechanical document")
        }
        try await stable(part)
        try check(part.project.template == .mechanical, "Double-click chose wrong project")
        opened[0].close()
        print("Dark template chooser, cancellation, filters and five project workspaces passed")
    }

    /// AppKit's view cache omits CAMetalLayer. Render that exact viewport
    /// into a same-size texture with the same ProVision settings.
    @MainActor private static func captureSplit(window: NSWindow, studio: Studio, metal: MetalCanvas, name: String)
        throws
    {
        guard let view = window.contentView, let device = studio.device, let input = studio.renderInput,
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { throw CADFailure("No split image") }
        view.cacheDisplay(in: view.bounds, to: image)
        let rect = metal.convert(metal.bounds, to: view)
        let ratio = Double(image.pixelsWide) / view.bounds.width
        let photo = try ProVision(device: device).photo(
            input, width: Int(rect.width * ratio), height: Int(rect.height * ratio))
        guard let context = NSGraphicsContext(bitmapImageRep: image) else { throw CADFailure("No drawing context") }
        let g = context.cgContext
        let y = view.isFlipped ? view.bounds.height - rect.maxY : rect.origin.y
        g.draw(photo, in: CGRect(x: rect.minX, y: y, width: rect.width, height: rect.height))
        try image.representation(using: .png, properties: [:])!.write(
            to: URL(fileURLWithPath: ".build/" + name + ".png"))
    }
}
