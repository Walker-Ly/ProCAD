import AppKit
import QuartzCore
import SwiftUI
import simd

/// AppKit integration harness. Runs a separate, transient test process.
@main
struct NativeTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.appearance = NSAppearance(named: .darkAqua)
        if let icon = NSImage(contentsOfFile: "Build/ProCAD.app/Contents/Resources/ProCAD.icns") {
            app.applicationIconImage = icon
        }
        Task { @MainActor in
            do {
                if !CommandLine.arguments.contains("--blueprint") && !CommandLine.arguments.contains("--templates") {
                    try await test()
                    try await testWelcomeEntry()
                }
                if !CommandLine.arguments.contains("--templates") { try await testBlueprint() }
                try await testTemplates()
                print("Native Studio, edits, undo, file loading and UI tests passed")
                exit(0)
            } catch {
                print("Studio verification failed. \(error.localizedDescription)")
                exit(1)
            }
        }
        app.run()
    }

    // Measure the actual default model separately from the longer replay
    // and visibility exercise. This is a warm process, not an OS cold boot.
    @MainActor private static func testWelcomeEntry() async throws {
        Opening.willReopen()
        let begin = CACurrentMediaTime()
        let doc = ProDocument.present(try .showroom())
        defer { doc.close() }
        guard let studio = doc.studio, let window = doc.windowControllers.first?.window,
            let root = window.contentView
        else { throw CADFailure("No welcome window.") }
        if !window.occlusionState.contains(.visible) {
            window.orderOut(nil)
            window.level = .floating
            window.makeKeyAndOrderFront(nil)
        }
        func findView<T: NSView>(_ type: T.Type, in parent: NSView) -> T? {
            if let found = parent as? T { return found }
            for child in parent.subviews {
                if let found = findView(type, in: child) { return found }
            }
            return nil
        }
        let animated = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && Opening.enabled
        try check(
            (studio.openingID != nil) == animated, "Reopening after closing all documents lost the launch setting")
        var skip: Double?
        var ready: Double?
        let deadline = begin + 10
        while CACurrentMediaTime() < deadline {
            if ready == nil, studio.device != nil, studio.scene != nil, !studio.busy { ready = CACurrentMediaTime() }
            if animated && skip == nil, let flight = findView(FlightCanvas.self, in: root),
                !flight.presentations.isEmpty
            {
                skip = CACurrentMediaTime()
                flight.keyDown(
                    with: NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil,
                        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 53)!)
                try check(studio.openingID == nil, "Esc failed on the first launch frames")
            }
            if let ready, studio.openingID == nil, !animated || skip != nil,
                findView(FlightCanvas.self, in: root) == nil, let metal = findView(MetalCanvas.self, in: root),
                metal.frames > 0, !metal.presentations.isEmpty
            {
                let p = metal.convert(NSPoint(x: metal.bounds.midX, y: metal.bounds.midY), to: root)
                if root.hitTest(p) === metal {
                    try check(
                        studio.problem == nil && studio.project.visibleCount > 0, "Opening skip left an empty view")
                    let now = CACurrentMediaTime()
                    print(
                        "Welcome · \(studio.project.visibleCount) visible · scene and device \(((ready-begin)*1000).display(1)) ms · first-frame Esc at \((skip ?? begin)-begin) s · usable viewport \(((now-begin)*1000).display(1)) ms"
                    )
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw CADFailure(studio.problem ?? "Timed out waiting for interactive showroom after early skip.")
    }
    @MainActor
    static func stable(_ studio: Studio) async throws {
        for _ in 0..<300 {
            if !studio.busy && studio.device != nil { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CADFailure(studio.problem ?? "Timed out waiting for the workspace.")
    }

    @MainActor
    static func snapshot(_ window: NSWindow, _ name: String) throws {
        guard let view = window.contentView else { throw CADFailure("Missing content view") }
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            throw CADFailure("Cannot cache native view")
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CADFailure("Unable to encode native view")
        }
        try data.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        print("\(name) window \(view.bounds.size)")
    }

    @MainActor
    static func test() async throws {
        let startWindow = CACurrentMediaTime()
        let project = Project.bearing
        let doc = ProDocument.present(project)
        guard let studio = doc.studio,
            let window = doc.windowControllers.first?.window
        else { throw CADFailure("Missing NSDocument window") }
        func intro(_ parent: NSView) -> FlightCanvas? {
            if let view = parent as? FlightCanvas { return view }
            for child in parent.subviews { if let view = intro(child) { return view } }
            return nil
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            // This harness runs as an accessory and may be entirely behind
            // the active app. The real player deliberately waits while hidden.
            // Expose only our test window during the visibility checks.
            let level = window.level
            defer { window.level = level }
            if !window.occlusionState.contains(.visible) {
                window.orderOut(nil)
                window.level = .floating
                window.makeKeyAndOrderFront(nil)
            }
            try check(studio.openingID != nil, "First window omitted Skyline")
            for _ in 0..<120 {
                if intro(window.contentView!) != nil { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            guard let film = intro(window.contentView!) else { throw CADFailure(studio.problem ?? "No launch canvas") }
            let playStart = CACurrentMediaTime()
            for _ in 0..<250 {
                if studio.openingID == nil { break }
                try await Task.sleep(for: .milliseconds(50))
            }
            let played = CACurrentMediaTime() - playStart
            let presentations = film.presentations.sorted()
            try check(
                studio.openingID == nil && presentations.count > 20 && played > 6.5,
                "Skyline did not finish. Visible \(window.occlusionState.contains(.visible)), played \(film.elapsed) s, presented \(presentations.count) frames."
            )
            if let a = presentations.first, let b = presentations.last, b > a {
                print(
                    "Skyline · \(presentations.count) presentations in \((b-a).display(3)) s · \((Double(presentations.count-1)/(b-a)).display(2)) fps"
                )
            }
            try await Task.sleep(for: .milliseconds(400))
            try check(studio.canReplaySkyline, "Skyline incorrectly unavailable")
            studio.replaySkyline()
            try check(!studio.canReplaySkyline, "Reentrant playback")
            for _ in 0..<120 {
                if let replay = intro(window.contentView!), replay.presentations.count > 2 {
                    window.orderOut(nil)
                    try await Task.sleep(for: .milliseconds(180))
                    let frozen = replay.elapsed
                    let frames = replay.presentations.count
                    try await Task.sleep(for: .milliseconds(320))
                    try check(
                        replay.isPaused && replay.elapsed == frozen && replay.presentations.count == frames,
                        "Skyline advanced while hidden")
                    window.makeKeyAndOrderFront(nil)
                    for _ in 0..<50 {
                        if replay.elapsed > frozen { break }
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    try check(
                        replay.elapsed > frozen && replay.elapsed - frozen < 0.25, "Skyline lost its place on return")
                    replay.keyDown(
                        with: NSEvent.keyEvent(
                            with: .keyDown, location: .zero, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false,
                            keyCode: 49)!)
                    break
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            try check(studio.openingID == nil, "Skyline replay could not be skipped")
            try await Task.sleep(for: .milliseconds(400))
            try check(intro(window.contentView!) == nil, "Skyline blocked the document after playback")
        } else {
            try check(studio.openingID == nil, "Reduce Motion ignored")
        }
        try await stable(studio)
        try check(studio.project == project && studio.problem == nil, "Sample model failed to load.")
        try await Task.sleep(for: .milliseconds(300))
        func metal(_ parent: NSView) -> MetalCanvas? {
            if let view = parent as? MetalCanvas { return view }
            for view in parent.subviews { if let found = metal(view) { return found } }
            return nil
        }
        guard let canvas = metal(window.contentView!) else { throw CADFailure("No live Metal view") }
        print("Live Metal \(canvas.drawableSize) rendered \(canvas.frames) frames")
        try check(
            canvas.frames > 0 && canvas.drawableSize.width > 500 && studio.problem == nil,
            "Live Metal viewport did not draw")
        let center = canvas.convert(NSPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), to: window.contentView)
        try check(window.contentView?.hitTest(center) === canvas, "A viewport overlay is blocking input")
        if let appeared = canvas.presentations.first {
            print("Document creation to first presentation \(((appeared-startWindow)*1000).display(1)) ms")
        }
        let count = canvas.frames
        let projected = studio.settings.camera.project(Point3(0, 0, 52), size: canvas.bounds.size)!
        studio.select(at: projected, size: canvas.bounds.size)
        try check(studio.selection != nil, "Live camera picking failed")
        studio.selection = nil
        studio.settings.camera.orbit(dx: 2, dy: 1)
        try await Task.sleep(for: .milliseconds(240))
        try check(canvas.frames > count, "Interactive update did not draw")
        try snapshot(window, "workspace")
        for op in Operation.allCases where NSImage(systemSymbolName: op.icon, accessibilityDescription: nil) == nil {
            print("Missing feature icon \(op.icon)")
        }
        let f = project.features[0]
        studio.selection = Selection(id: f.id)
        window.setContentSize(CGSize(width: 1080, height: 710))
        try await Task.sleep(for: .milliseconds(300))
        try snapshot(window, "compact")
        var changed = f
        changed.size.x = 150
        studio.edit(changed)
        try await stable(studio)
        try check(
            studio.project.features.first?.size.x == 150 && studio.scene?.view.rebuilt == 1, "Edit did not regenerate")
        try check(studio.undoManager?.canUndo == true, "No undo manager")
        studio.undoManager?.undo()
        try check(studio.project == project, "Undo did not restore model")
        studio.undoManager?.redo()
        try check(studio.project.features.first?.size.x == 150, "Redo failed")
        var invalid = f
        invalid.size.x = -2
        studio.edit(invalid)
        try await stable(studio)
        try check(studio.problem != nil && studio.project.features.first?.size.x == 150, "Invalid edit was accepted")
        studio.problem = nil
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("procad")
        try await doc.save(to: file, ofType: Folio.typeID, for: .saveToOperation)
        let disk = try Folio.decode(Folio.read(file))
        try check(disk == studio.project, "Asynchronous file write changed the model")
        try FileManager.default.removeItem(at: file)
        let stableID = studio.scene!.bodies[0].generation
        var replacement = studio.project
        replacement.features[0].size.x = 151
        studio.apply(replacement, label: "Discarded edit")
        studio.stopEdit()
        try await Task.sleep(for: .milliseconds(50))
        try check(
            !studio.busy && studio.scene!.bodies[0].generation == stableID, "An obsolete transaction was published")
        let saved = try doc.data(ofType: Folio.typeID)
        let reopened = try ProDocument(type: Folio.typeID)
        try reopened.read(from: saved, ofType: Folio.typeID)
        reopened.makeWindowControllers()
        try check(reopened.studio?.project == studio.project, "Round trip through NSDocument")
        reopened.close()
        try check(studio.settings.camera.span.isFinite, "Undefined camera")
        let source = try PlanDrawing.read(url: URL(fileURLWithPath: "Examples/Studio.dxf"))
        let proposal = try source.model(
            from: source.segments.filter { $0.layer == "A-WALL" }, scale: 1, height: 2700, thickness: 150, slab: true,
            options: true)
        studio.apply(proposal, label: "Plan", fit: true)
        try await stable(studio)
        try check(studio.project.visibleCount == 14 && studio.scene?.view.count == 14, "Plan did not generate geometry")
        studio.combine(.union, proposal.features[0].id, proposal.features[1].id)
        try await stable(studio)
        try check(
            studio.project.features.last?.operation == .union && studio.project.visibleCount == 13, "Plan union failed")
        let screens: [(Editor, String)] = [
            (.guide, "guide"),
            (.commands, "commands"), (.sketch(.make(.loft)), "sketch"), (.plan(source), "plan"), (.photo, "photo"),
            (.material, "materials"),
            (.export, "exchange"),
        ]
        for (editor, name) in screens {
            studio.editor = editor
            try await Task.sleep(for: .milliseconds(420))
            guard let sheet = window.attachedSheet else { throw CADFailure("Missing \(name) sheet") }
            try snapshot(sheet, name)
            studio.editor = nil
            try await Task.sleep(for: .milliseconds(320))
        }
        let site = Project.courtyard
        studio.mode = .build
        studio.apply(site, label: "Building", fit: true)
        try await stable(studio)
        let wall = site.features.first { $0.operation == .wall }!
        studio.selection = Selection(id: wall.id)
        try await Task.sleep(for: .milliseconds(300))
        try snapshot(window, "construction")
        let tools: [(Editor, String)] = [
            (.component(wall, false), "wall"), (.openings(wall), "openings"), (.levels, "levels"),
            (.takeoff, "takeoff"), (.sheet, "plot"), (.review(.rooms), "rooms"), (.review(.schedule), "schedule"),
            (.review(.coordination), "clashes"),
        ]
        for (editor, name) in tools {
            studio.editor = editor
            try await Task.sleep(for: .milliseconds(465))
            guard let sheet = window.attachedSheet else { throw CADFailure("Missing \(name) sheet") }
            try snapshot(sheet, name)
            studio.editor = nil
            try await Task.sleep(for: .milliseconds(300))
        }
        let kitchen = try Project.showroom()
        studio.start(kitchen)
        try await stable(studio)
        window.setContentSize(CGSize(width: 1380, height: 860))
        for (editor, name) in [(Editor.lookbook, "lookbook"), (.cabinetry, "cabinetry"), (.review(.cuts), "cutlist")] {
            studio.editor = editor
            try await Task.sleep(for: .milliseconds(1100))
            guard let sheet = window.attachedSheet else { throw CADFailure("Missing \(name) sheet") }
            try snapshot(sheet, name)
            studio.editor = nil
            try await Task.sleep(for: .milliseconds(320))
        }
        // Submit a continuous 120 Hz input stream to the actual view.
        // Count CAMetalDrawable presentations, not command-buffer completion.
        func event(_ eventType: NSEvent.EventType, _ i: Int) -> NSEvent {
            NSEvent.mouseEvent(
                with: eventType, location: NSPoint(x: 430 + i, y: 310), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: i, clickCount: 1, pressure: 1)!
        }
        canvas.presentations.removeAll()
        let beforeFrames = canvas.frames
        canvas.mouseDown(with: event(.leftMouseDown, 0))
        let start = ContinuousClock.now
        for i in 1...240 {
            canvas.mouseDragged(with: event(.leftMouseDragged, i))
            try await Task.sleep(until: start.advanced(by: .microseconds(i * 8333)), clock: .continuous)
        }
        canvas.mouseUp(with: event(.leftMouseUp, 240))
        try await Task.sleep(for: .milliseconds(200))
        let samples = canvas.presentations.sorted()
        if let first = samples.first, let last = samples.last, last > first {
            let intervals = zip(samples.dropFirst(), samples).map { ($0 - $1) * 1000 }.sorted()
            print(
                "Live orbit \(canvas.drawableSize), \(kitchen.features.count) bodies, \(samples.count) presents, \((Double(samples.count-1)/(last-first)).display(2)) fps, p95 \(intervals[intervals.count*95/100].display(2)) ms"
            )
        } else {
            print("No drawable presentation timestamps available")
        }
        try check(canvas.frames > beforeFrames && studio.problem == nil, "No interactive frames rendered")
        func testTour(_ project: Project, _ name: String) async throws {
            func liveCanvas(_ parent: NSView) -> WalkCanvas? {
                if let v = parent as? WalkCanvas { return v }
                for child in parent.subviews { if let v = liveCanvas(child) { return v } }
                return nil
            }
            studio.start(project)
            try await stable(studio)
            studio.beginWalk()
            guard let walk = studio.walk else { throw CADFailure(studio.problem ?? "No walkthrough") }
            try await Task.sleep(for: .milliseconds(530))
            guard let surface = liveCanvas(window.contentView!) else { throw CADFailure("Missing walking surface") }
            let pickPoint = CGPoint(x: surface.bounds.midX, y: surface.bounds.midY)
            let onWindow = surface.convert(pickPoint, to: window.contentView)
            try check(window.contentView?.hitTest(onWindow) === surface, "Walk overlay intercepted center")
            try check(surface.frames > 0, "Camera failed to present")
            let before = walk.motion.pose
            let oldGeneration = studio.scene!.bodies[0].generation
            let startFrames = surface.frames
            func key(_ down: Bool, _ symbol: String, _ number: UInt16) -> NSEvent {
                NSEvent.keyEvent(
                    with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: symbol, charactersIgnoringModifiers: symbol, isARepeat: false, keyCode: number)!
            }
            surface.presentations.removeAll()
            surface.handle(key(true, "w", 13))
            try await Task.sleep(for: .milliseconds(380))
            surface.handle(key(false, "w", 13))
            try check(simd_distance(walk.motion.pose.position, before.position) > 80, "Walk did not advance")
            surface.handle(key(true, "", 123))
            try await Task.sleep(for: .milliseconds(1250))
            surface.handle(key(false, "", 123))
            try check(abs(walk.motion.pose.yaw - before.yaw) > 0.7, "Walk did not turn")
            try check(surface.frames > startFrames + 12, "Insufficient walkthrough updates")
            let displayed = surface.presentations.sorted()
            if let a = displayed.first, let b = displayed.last, b > a {
                print(
                    "Walkthrough \(name) · \(surface.drawableSize) · \(displayed.count) real presentations · \((Double(displayed.count-1)/(b-a)).display(2)) fps"
                )
            }
            walk.jump(level: walk.plan.level)
            walk.pick(pickPoint, size: surface.bounds.size)
            try check(walk.selected != nil, "No surface under reticle")
            if let id = walk.options.last?.id {
                let p = walk.motion.pose
                walk.setAlternative(id)
                try check(
                    walk.motion.pose == p && walk.quote.delta != nil && walk.quote.delta != 0,
                    "Option with price difference")
                walk.setAlternative(nil)
            }
            walk.choose(name == "kitchen" ? .counter : .flooring)
            walk.apply(.soapstone)
            try await Task.sleep(for: .milliseconds(160))
            try check(
                studio.scene!.bodies[0].generation == oldGeneration && walk.quote.delta != nil && walk.quote.delta != 0,
                "Material/estimate update")
            let original = walk.motion.pose
            surface.handle(key(true, " ", 49))
            try check(walk.showingA && walk.motion.pose == original, "A preview changed camera")
            surface.handle(key(true, " ", 49))
            try check(!walk.showingA && walk.motion.pose == original, "B preview changed camera")
            try walk.saveStation("Preview")
            try walk.saveLook("Finish test")
            let data = try doc.data(ofType: Folio.typeID)
            let restored = try Folio.decode(data)
            try check(
                restored.stations?.last?.name == "Preview" && restored.looks?.last?.name == "Finish test",
                "Save during walk")
            try await Task.sleep(for: .milliseconds(4400))
            try check(walk.message == nil, "Unexpected walk error")
            try snapshot(window, "walk-" + name)
            for (panel, label) in [(WalkSession.Panel.cost, "prices"), (.snapshot, "walk-photo")] {
                walk.panel = panel
                try await Task.sleep(for: .milliseconds(890))
                guard let sheet = window.attachedSheet else { throw CADFailure("No walkthrough sheet") }
                try snapshot(sheet, label + "-" + name)
                walk.panel = nil
                try await Task.sleep(for: .milliseconds(350))
            }
            surface.handle(key(true, "", 53))
            try await Task.sleep(for: .milliseconds(400))
            try check(studio.walk == nil && studio.project == restored, "Walk did not return to modeling")
        }
        try await testTour(proposal, "plan")
        try await testTour(kitchen, "kitchen")
        try await drawings(window, studio)

        doc.updateChangeCount(.changeCleared)
        doc.close()
    }

    @MainActor static func drawings(_ window: NSWindow, _ studio: Studio) async throws {
        let house = try Project.juniper()
        studio.start(house)
        try await stable(studio)
        try check(studio.mode == .exterior, "House workspace")
        studio.beginWalk()
        guard let visit = studio.walk else { throw CADFailure("No house walkthrough") }
        try await Task.sleep(for: .milliseconds(430))
        visit.panel = .tour
        try await Task.sleep(for: .milliseconds(900))
        guard let dialog = window.attachedSheet else { throw CADFailure("No tour controls") }
        try snapshot(dialog, "promenade")
        let route = try ClientRoute(
            project: house, scene: visit.scene, stations: visit.stations, speed: 1650, pause: 0.25)
        visit.play(route)
        try await Task.sleep(for: .milliseconds(1850))
        let traveler = visit.motion
        try check(traveler.elapsed > 0.35 && traveler.tour != nil, "Guided playback failed to run from dialog")
        traveler.pauseOrResume()
        let hold = traveler.pose
        try await Task.sleep(for: .milliseconds(330))
        try check(traveler.pose == hold && !traveler.inMotion, "Tour did not pause")
        visit.setAlternative(house.looks![1].id)
        try check(visit.bID != nil && traveler.tour != nil, "Finish change interrupted tour")
        traveler.pauseOrResume()
        try await Task.sleep(for: .milliseconds(520))
        try check(traveler.pose != hold, "Tour did not resume")
        traveler.set(.left, down: true)
        traveler.set(.left, down: false)
        try check(traveler.tour == nil, "Manual movement must override guided playback")
        visit.close()
        studio.start(house)
        try await stable(studio)
        print("Promenade guided playback, live options, pause, resume and manual override passed")
        for mode in [WorkspaceMode.exterior, .landscape, .interiors] {
            studio.mode = mode
            try await Task.sleep(for: .milliseconds(250))
            try snapshot(window, "studio-" + mode.rawValue)
        }
        for c in Category.allCases where NSImage(systemSymbolName: c.icon, accessibilityDescription: nil) == nil {
            throw CADFailure("Missing category icon " + c.rawValue)
        }
        for t in [SiteTool.roof, .skin, .infill, .fixture, .row, .pergola] {
            studio.editor = .site(t)
            try await Task.sleep(for: .milliseconds(510))
            guard let panel = window.attachedSheet else { throw CADFailure("Missing site assembly UI") }
            try snapshot(panel, "kit-" + t.rawValue.replacingOccurrences(of: " ", with: "-"))
            studio.editor = nil
            try await Task.sleep(for: .milliseconds(320))
        }
        studio.mode = .drawings
        func surface(_ root: NSView) -> DrawingBoard? {
            if let board = root as? DrawingBoard { return board }
            for child in root.subviews { if let board = surface(child) { return board } }
            return nil
        }
        for _ in 0..<200 {
            if surface(window.contentView!)?.draft.plate != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard var board = surface(window.contentView!) else { throw CADFailure("Missing native drawing surface") }
        var draft = board.draft
        try check(draft.plate != nil && draft.kind == .floor, "Floor plan projection")
        try snapshot(window, "draft")
        var book = draft.book
        book.style = .blueprint
        draft.applyBook(book, label: "Blueprint style")
        draft.activate(.mark(.dimension))
        func click(_ point: Point2) throws {
            let loc = board.screen(point)
            guard let p = board.world(loc) else { throw CADFailure("Drawing point outside paper.") }
            try check(simd_distance(p, point) < 1e-5, "Board inverse")
            let real = board.convert(loc, to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let e = NSEvent.mouseEvent(
                    with: type, location: real, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 4, clickCount: 1, pressure: 1)!
                if type == .leftMouseDown { board.mouseDown(with: e) } else { board.mouseUp(with: e) }
            }
        }
        let wall = house.features.first { $0.component?.category == .wall }!
        try click(wall.start)
        try click(wall.end)
        try await Task.sleep(for: .milliseconds(280))
        try check(draft.page.annotations.last?.a.body == wall.id, "Typed endpoint did not attach")
        try snapshot(window, "draft-annotated")
        studio.undoManager?.undo()
        try await Task.sleep(for: .milliseconds(120))
        try check(draft.page.annotations.isEmpty, "Drawing undo failed")
        studio.undoManager?.redo()
        try await Task.sleep(for: .milliseconds(120))
        try check(!draft.page.annotations.isEmpty, "Drawing redo failed")
        draft.snap = false
        draft.grid = 0
        let originalCount = studio.project.features.count
        draft.activate(.measure(.region))
        draft.itemName = "Floor sample"
        for p in [
            Point2(-1200, -1800), Point2(2800, -1800), Point2(2800, 1200), Point2(300, 1200), Point2(300, -200),
            Point2(-1200, -200),
        ] {
            try click(p)
        }
        draft.closeSurface()
        try await Task.sleep(for: .milliseconds(200))
        guard let traced = draft.selectedItem else { throw CADFailure(studio.problem ?? "No saved takeoff") }
        try check(
            abs(traced.path.quantity - 9_900_000) < 1e-4 && studio.project.features.count == originalCount,
            "Plan takeoff changed the model or lost a corner")
        draft.changeItem {
            $0.rate = 20
            $0.allowance = 5
        }
        try check(draft.page.pricedSubtotal == Decimal(string: "207.90"), "Sheet quote subtotal")
        draft.vertex = 0
        draft.moveVertex = true
        try click(Point2(-1300, -1800))
        try await Task.sleep(for: .milliseconds(120))
        try check(draft.selectedItem?.path != traced.path && !draft.moveVertex, "Corner edit")
        studio.undoManager?.undo()
        try await Task.sleep(for: .milliseconds(120))
        try check(draft.selectedItem?.path == traced.path && draft.selectedItem?.rate == 20, "Undo takeoff corner")
        studio.undoManager?.redo()
        try check(draft.selectedItem?.path != traced.path && draft.selectedItem?.rate == 20, "Redo takeoff corner")
        studio.undoManager?.undo()
        try check(
            draft.selectedItem?.path == traced.path && draft.page.pricedSubtotal == Decimal(string: "207.90"),
            "Undo preserves pricing independently of geometry")
        draft.activate(.measure(.count))
        draft.itemName = "Pendant light"
        draft.itemSymbol = .light
        try click(Point2(-3600, -1400))
        try click(Point2(-3600, 1150))
        draft.closeSurface()
        try await Task.sleep(for: .milliseconds(330))
        try check(
            draft.page.items.count == 2 && draft.page.unpriced == 1 && draft.selectedItem?.path.quantity == 2,
            "Traced fixtures")
        try snapshot(window, "draft-tally")
        studio.editor = .tallyReport
        try await Task.sleep(for: .milliseconds(500))
        guard let report = window.attachedSheet else { throw CADFailure("Missing manual 2D quantity review") }
        try snapshot(report, "tally-report")
        studio.editor = nil
        try await Task.sleep(for: .milliseconds(400))
        draft.removeMark()
        try check(draft.page.items.count == 1, "Selection did not remove the trace")
        let floor = draft.page.items[0]
        studio.editor = .traceBuild(draft.page, floor)
        try await Task.sleep(for: .milliseconds(500))
        guard let builder = window.attachedSheet else { throw CADFailure("No trace-to-model builder") }
        try snapshot(builder, "trace-builder")
        studio.buildTrace(floor, on: draft.page, level: draft.level!, using: TraceBuild(.part(.flooring)))
        try await stable(studio)
        try await Task.sleep(for: .milliseconds(480))
        try check(
            studio.mode == .interiors && studio.project.features.count == originalCount + 1
                && studio.selected?.operation == .extrude, "2D measurement to editable 3D floor")
        studio.undoManager?.undo()
        try await Task.sleep(for: .milliseconds(200))
        try check(
            studio.project.features.count == originalCount
                && studio.project.sheets.pages.first(where: { $0.kind == .floor })?.items.first?.assembly == nil,
            "3D placement undo")
        studio.mode = .drawings
        for _ in 0..<200 {
            if surface(window.contentView!)?.draft.plate != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard let restoredBoard = surface(window.contentView!) else {
            throw CADFailure("Missing board after creating 3D geometry")
        }
        board = restoredBoard
        draft = board.draft
        draft.snap = true
        draft.grid = 100
        print("Tally mouse input, corner edits, undo, item counts and CSV dialog passed")
        draft.view(.site)
        draft.activate(.plant(.tree))
        for _ in 0..<200 {
            if draft.plate != nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(220))
        try click(Point2(-6800, -6500))
        try await stable(studio)
        try check(
            studio.project.features.count == house.features.count + 1 && studio.selected?.operation == .tree,
            "Drawing to 3D placement failed")
        draft.cancel()
        try await Task.sleep(for: .milliseconds(470))
        try snapshot(window, "draft-landscape")
        window.setContentSize(CGSize(width: 1050, height: 692))
        try await Task.sleep(for: .milliseconds(330))
        try snapshot(window, "draft-compact")
        studio.editor = .sheet
        try await Task.sleep(for: .milliseconds(1250))
        guard let panel = window.attachedSheet else { throw CADFailure("No publish dialog") }
        try snapshot(panel, "publish")
        studio.editor = nil
        try await Task.sleep(for: .milliseconds(310))
        print("Native drawing board, paper mapping, dimension pinning, undo/redo, placement and publisher passed")
        studio.start(try Project.hillside())
        try await stable(studio)
        studio.editor = .grade(studio.project.features[0])
        try await Task.sleep(for: .milliseconds(840))
        guard let gradePanel = window.attachedSheet else { throw CADFailure("No contour dialog") }
        try snapshot(gradePanel, "grade")
        studio.editor = nil
        try await Task.sleep(for: .milliseconds(410))
        studio.mode = .drawings
        try await Task.sleep(for: .milliseconds(510))
        try check(surface(window.contentView!)?.draft.plate?.model.grades.count == 1, "No site plan overlay")
        try snapshot(window, "draft-grade")
    }
}
