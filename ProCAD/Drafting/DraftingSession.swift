import AppKit
import Combine
import Foundation
import simd

enum DraftTool: Equatable {
    case select, pan, wall, room
    case opening(Aperture.Kind)
    case fixture(FixtureKit.Kind)
    case move(PartID)
    case mark(DraftMark.Kind)
    case plant(Category)
    case surface(Category)
    case measure(TallyKind)
    var title: String {
        switch self {
        case .select: "Select"
        case .pan: "Pan"
        case .wall: "Wall"
        case .room: "Room"
        case .opening(let type): type.rawValue
        case .fixture(let k): k.rawValue
        case .move: "Move"
        case .mark(let k): k.rawValue
        case .plant(let c), .surface(let c): c.rawValue
        case .measure(let kind): kind.title
        }
    }
    var mark: DraftMark.Kind? {
        if case .mark(let value) = self { return value }
        return nil
    }
    var placement: Bool {
        switch self {
        case .wall, .room, .opening, .fixture, .plant, .surface, .move: true
        default: false
        }
    }
    var measurement: TallyKind? {
        if case .measure(let kind) = self { return kind }
        return nil
    }
    var fillsBoundary: Bool {
        if case .surface = self { return true }
        return measurement == .region
    }
}

struct DrawingRequest: Equatable {
    var project: Project
    var scene: ObjectIdentifier?
    var view: DrawingKind
    var level: PartID?
    var cut: Double
    var hidden: [SheetLayer]
    var onlyVisible: Bool
}

/// Drafting is another editor of the same document. Only clicks and edits
/// create revisions. Hover, camera navigation and projection do not.
@MainActor final class DraftPointer: ObservableObject {
    @Published var position = Point2.zero
}
@MainActor final class DraftingSession: ObservableObject {
    let studio: Studio
    @Published private(set) var linework: Linework?
    @Published private(set) var complete: DrawingRequest?
    @Published private(set) var working = false
    @Published private(set) var failure: String?
    @Published var chosen: UUID?
    @Published var tool: DraftTool = .select
    @Published var pending: [DraftPin] = []
    @Published var grid = 100.0
    @Published var snap = true
    @Published var ortho = false
    @Published var literal = ""
    @Published var itemName = ""
    @Published var itemSymbol = TallySymbol.marker
    @Published var vertex = 0
    @Published var moveVertex = false
    @Published var thickness = 150.0
    @Published var height = 2700.0
    @Published var finish = Finish.sandstone
    @Published var offset = 18.0
    @Published var dashed = false
    @Published var relocate: Bool?
    @Published var roomLocation: Int?
    @Published var zoom = 1.0
    @Published var offsetXY = Point2.zero
    let pointer = DraftPointer()
    let fallbackLevel = Level(name: "Level 1", elevation: 0)
    let preview = PlanPreview()
    @Published var continuous = false
    @Published var roomFloor = true
    @Published var furnitureSize = FixtureKit.Kind.sofa.defaults
    @Published var rotation = 0.0
    @Published var hingeAtStart = true
    @Published var swing = 90.0
    @Published var sill = 850.0
    var chainStart: Point2?
    var wallSnap = 120.0
    @Published var framing = 0
    @Published var gridVisible = false
    private var serial = 0

    init(_ studio: Studio) {
        self.studio = studio
        if studio.splitPlan {
            gridVisible = true
            continuous = true
            if studio.project.features.isEmpty {
                tool = .wall
                finish = .plaster
            }
        }
    }
    var project: Project { studio.project }
    var book: DrawingBook { project.sheets }
    var level: Level? {
        let levels = project.building?.levels ?? []
        return levels.first(where: { $0.id == studio.drawingLevel }) ?? levels.first
    }
    var kind: DrawingKind { studio.drawingKind ?? project.defaultView }
    var page: DrawingPage {
        let index = project.building?.levels.firstIndex(where: { $0.id == level?.id }) ?? 0
        return book.page(kind, level: level, index: index)
    }
    var selected: DraftMark? { page.annotations.first { $0.id == chosen } }
    var selectedItem: TallyItem? { page.items.first { $0.id == chosen } }
    var plate: Bluebook? {
        guard let linework, complete == request else { return nil }
        return Bluebook(project, model: linework, page: page, book: book)
    }
    var request: DrawingRequest {
        var snapshot = project
        snapshot.drawings = nil
        snapshot.tracing?.opacity = 0.38
        let p = page
        return DrawingRequest(
            project: snapshot, scene: studio.scene.map(ObjectIdentifier.init), view: kind, level: p.levelID,
            cut: p.cut, hidden: p.hidden.filter { $0 != .marks && $0 != .tally }, onlyVisible: p.visibleOnly)
    }
    var hint: String {
        switch tool {
        case .opening: return "Click a wall at the opening center · Esc to finish"
        case .fixture: return "Click to place · R to rotate · Esc to finish"
        case .move: return "Click a new center · Esc to cancel"
        case .room: return "Drag between opposite outside corners"
        case .wall where continuous:
            return pending.isEmpty
                ? "Start a wall run · Shift to align" : "Next corner · Return ends the run · Esc to select"
        default: break
        }
        if moveVertex { return "Pick a new point · Esc to cancel" }
        if let type = tool.measurement {
            let what = type == .count ? "each location" : "the corners"
            return "Click \(what) · Return to finish · Backspace to undo · Esc to cancel"
        }
        if roomLocation != nil { return "Click inside the room to position its label · Esc to cancel" }
        if let relocate { return "Pick a new " + (relocate ? "start" : "end") + " or press Esc" }
        if case .surface = tool {
            return pending.isEmpty
                ? "Click the boundary corners" : "Click the next corner · Return to close · Esc to cancel"
        }
        if tool == .pan { return "Drag the sheet · Scroll to zoom · F to fit" }
        if tool == .select { return "Click to select · Double-click a part to edit · Scroll to zoom" }
        if tool.mark == .note
            || {
                if case .plant = tool { return true }
                return false
            }()
        {
            return "Click a position on the drawing"
        }
        return pending.isEmpty
            ? "Choose the first point · Shift for orthogonal" : "Choose the second point · Esc to cancel"
    }
    func load(_ key: DrawingRequest) async {
        guard complete != key || linework == nil else { return }
        serial += 1
        let stamp = serial
        failure = nil
        guard let scene = studio.scene else {
            linework = nil
            working = false
            return
        }
        working = true
        defer { if stamp == serial { working = false } }
        let page = page
        let token = CancelToken()
        let worker = Task.detached(priority: .userInitiated) {
            try Linework(project: key.project, scene: scene, page: page, token: token)
        }
        do {
            let new = try await withTaskCancellationHandler(
                operation: { try await worker.value },
                onCancel: {
                    worker.cancel()
                    token.cancel()
                })
            try Task.checkCancellation()
            guard stamp == serial, key == request else { return }
            linework = new
            complete = key
        } catch is CancellationError { return } catch {
            if serial == stamp {
                linework = nil
                failure = error.localizedDescription
            }
        }
    }
    func view(_ kind: DrawingKind) {
        cancel()
        studio.drawingKind = kind
        fit()
    }
    func switchLevel(_ id: PartID) {
        cancel()
        studio.drawingLevel = id
        fit()
    }
    func fit() {
        framing &+= 1
        zoom = 1
        offsetXY = .zero
    }
    func activate(_ new: DraftTool) {
        preview.clear()
        chainStart = nil
        pending = []
        chosen = nil
        relocate = nil
        moveVertex = false
        vertex = 0
        roomLocation = nil
        studio.problem = nil
        tool = new
        if new.placement {
            if case .move = new {} else { studio.selection = nil }
        }
        if new.placement
            && (!kind.plan || kind == .ceiling || kind == .grading || kind == .roof
                || (live && kind != .floor && kind != .interiors))
        {
            studio.drawingKind = .floor
            fit()
        }
        switch new {
        case .opening(let type):
            studio.drawingKind = .floor
            thickness = type == .door ? 900 : 1200
            height = type == .door ? 2100 : 1300
            sill = 850
        case .fixture(let type):
            let kit = FixtureKit(level: activeLevel, kind: type)
            furnitureSize = kit.size
            finish = kit.finish
            rotation = 0
            if !live { studio.drawingKind = .floor }
        case .wall, .room:
            thickness = 150
            height = 2700
            finish = .plaster
        case .plant(let c):
            if !live { studio.drawingKind = .site }
            thickness = c.defaults.x
            height = c.defaults.z
            finish = c.finish
        case .surface(let c):
            if !live { studio.drawingKind = c.landscape || c == .deck ? .site : .interiors }
            thickness = c.defaults.z
            finish = c.finish
        case .measure:
            itemName = ""
            itemSymbol = .marker
            studio.selection = nil
        default: break
        }
        if new != .select && new != .pan { studio.showInspector = true }
    }
    func cancel() { activate(.select) }
    func applyBook(_ value: DrawingBook, label: String) {
        var revision = project
        revision.drawings = value
        studio.restyle(revision, label: label)
    }
    func updatePage(_ label: String = "Drawing settings", _ changes: (inout DrawingPage) -> Void) {
        var proposal = book
        var p = page
        changes(&p)
        proposal.save(p)
        applyBook(proposal, label: label)
    }
    func changeMark(_ mutate: (inout DraftMark) -> Void) {
        guard let chosen else { return }
        updatePage("Edit annotation") { p in
            if let i = p.annotations.firstIndex(where: { $0.id == chosen }) { mutate(&p.annotations[i]) }
        }
    }
    func removeMark() {
        guard let chosen else { return }
        if selectedItem != nil {
            updatePage("Remove measurement") { p in
                p.tally?.removeAll { $0.id == chosen }
                if p.items.isEmpty { p.tally = nil }
            }
            moveVertex = false
        } else {
            updatePage("Delete annotation") { $0.annotations.removeAll { $0.id == chosen } }
        }
        self.chosen = nil
        relocate = nil
    }
    func assign(_ pin: DraftPin) {
        if let start = relocate {
            changeMark { mark in
                if start { mark.a = pin } else { mark.b = pin }
                if mark.kind == .note {
                    mark.a = pin
                    mark.b = pin
                }
            }
            relocate = nil
        }
    }
    func pick(_ pin: DraftPin, precision: Double, doubleClick: Bool = false) {
        guard !studio.busy, !working, plate != nil else { return }
        preview.clear()
        if moveVertex {
            editPoints { $0[$1] = pin.position }
            return
        }
        if let roomLocation, let room = linework?.rooms.first(where: { $0.id == roomLocation }), let level {
            guard room.contains(pin.position) else {
                studio.problem = "Choose a position inside the selected room."
                return
            }
            var b = book
            b.label(room, on: level.id, name: book.tag(for: room, level: level.id)?.name ?? room.name, at: pin.position)
            applyBook(b, label: "Position room label")
            self.roomLocation = nil
            studio.problem = nil
            return
        }
        if relocate != nil {
            assign(pin)
            return
        }
        switch tool {
        case .pan: return
        case .measure(let type):
            if (doubleClick && pending.count >= type.minimum)
                || (type == .region && pending.count >= 3
                    && simd_distance(pin.position, pending[0].position) <= precision)
            {
                finishMeasurement()
            } else if pending.count >= MeasuredPath.limit {
                studio.problem = "Finish this trace before adding more points."
            } else if pending.last?.position == pin.position
                || (type == .count && pending.contains(where: { $0.position == pin.position }))
            {
                studio.problem = "That location has already been marked."
            } else {
                // This is an independent record of the original takeoff.
                pending.append(DraftPin(pin.position))
                studio.problem = nil
            }
        case .select: select(pin.position, distance: precision, doubleClick: doubleClick)
        case .mark(let kind):
            if kind.needsText && literal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                studio.problem = "Enter the note text in the inspector before placing it."
                return
            }
            if kind != .note && pending.isEmpty {
                pending = [pin]
                return
            }
            let first = pending.first ?? pin
            let mark = DraftMark(kind: kind, a: first, b: pin, text: literal, offset: offset, dashed: dashed)
            if kind != .note && mark.dimension(project) < 1e-7 {
                studio.problem = "The two points do not define a measurable \(kind.rawValue.lowercased())."
                return
            }
            studio.problem = nil
            updatePage("Draw " + kind.rawValue) { p in
                p.annotations.append(mark)
                p.hidden.removeAll { $0 == .marks }
            }
            pending = []
            if page.annotations.contains(where: { $0.id == mark.id }) { chosen = mark.id }
        case .wall, .room:
            guard let first = pending.first else {
                pending = [pin]
                return
            }
            if first.position == pin.position {
                if doubleClick { endRun() }
                return
            }
            commit(at: pin.position)
        case .opening, .fixture, .plant, .move:
            commit(at: pin.position)
        case .surface:
            if pending.count >= 3 && (doubleClick || simd_distance(pin.position, pending[0].position) <= precision) {
                closeSurface()
            } else if pending.last?.position != pin.position {
                if pending.count < 2048 {
                    pending.append(pin)
                } else {
                    studio.problem = "Use 2,048 or fewer corners per surface."
                }
            }
        }
    }
    func endRun() {
        preview.clear()
        pending = []
        chainStart = nil
    }
    func closeSurface() {
        guard !studio.busy else { return }
        if tool.measurement != nil {
            finishMeasurement()
            return
        }
        if tool == .wall {
            endRun()
            return
        }
        guard case .surface = tool else { return }
        commit(at: .zero)
    }
    func resolve(_ p: Point2, radius: Double, shift: Bool) -> DraftPin {
        if tool == .select && relocate == nil && !moveVertex { return DraftPin(p) }
        if case .opening = tool {
            wallSnap = max(15, radius)
            if let wall = project.closestWall(at: p, level: activeLevel.id, tolerance: wallSnap) {
                let x = dot(p - wall.start, wall.direction)
                return DraftPin(wall.start + wall.direction * (grid > 0 ? (x / grid).rounded() * grid : x))
            }
            return DraftPin(p)
        }
        var pin = linework?.snap(p, distance: snap ? radius : 0, grid: grid) ?? DraftPin(p)
        if snap, let start = chainStart, simd_distance(start, p) < radius { pin = DraftPin(start) }
        if (ortho || shift) && tool != .room, let origin = pending.last?.position {
            let delta = simd_abs(pin.position - origin)
            let i = delta.x > delta.y ? 1 : 0
            if pin.position[i] != origin[i] {
                var value = pin.position
                value[i] = origin[i]
                pin = DraftPin(value)
            }
        }
        return tool.measurement != nil || moveVertex ? DraftPin(pin.position) : pin
    }

    func finishMeasurement() {
        guard let type = tool.measurement else { return }
        do {
            let path = try MeasuredPath(type, pending.map(\.position))
            let trimmed = itemName.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallback = type == .count ? itemSymbol.rawValue : type.title
            let item = TallyItem(name: trimmed.isEmpty ? fallback : trimmed, path: path, symbol: itemSymbol)
            try item.validate()
            updatePage("Measure " + item.name) { p in
                p.tally = p.items + [item]
                p.hidden.removeAll { $0 == .tally }
            }
            guard page.items.last?.id == item.id else { return }
            selectItem(item)
        } catch { studio.problem = error.localizedDescription }
    }
    func selectItem(_ item: TallyItem, near p: Point2? = nil) {
        cancel()
        studio.selection = nil
        chosen = item.id
        vertex = p.map(item.path.nearest) ?? 0
        studio.showInspector = true
    }
    func changeItem(_ edit: (inout TallyItem) -> Void) {
        guard let chosen else { return }
        updatePage("Edit measurement") { p in
            if let i = p.items.firstIndex(where: { $0.id == chosen }) { edit(&p.tally![i]) }
        }
    }
    func editPoints(_ edit: (inout [Point2], Int) -> Void) {
        guard let current = selectedItem else {
            moveVertex = false
            return
        }
        var points = current.path.points
        guard points.indices.contains(vertex) else {
            moveVertex = false
            return
        }
        edit(&points, vertex)
        do {
            let updated = try MeasuredPath(current.path.kind, points)
            studio.problem = nil
            changeItem { $0.path = updated }
            vertex = min(vertex, points.count - 1)
            moveVertex = false
        } catch { studio.problem = error.localizedDescription }
    }

    private func select(_ p: Point2, distance: Double, doubleClick: Bool) {
        if page.showsTally, let item = page.items.last(where: { $0.path.hits(p, tolerance: distance) }) {
            selectItem(item, near: p)
            return
        }
        if !page.hidden.contains(.marks) {
            for item in page.annotations.reversed() {
                let (a, b, _) = item.points(project)
                let v = b - a
                let t = min(1, max(0, dot(p - a, v) / max(1e-10, simd_length_squared(v))))
                var d = min(simd_distance(a, p), simd_distance(b, p))
                if item.kind == .line || item.kind == .leader { d = min(d, simd_distance(p, a + t * v)) }
                if item.kind == .circle { d = min(d, abs(simd_distance(p, a) - simd_length(v))) }
                if d < distance {
                    chosen = item.id
                    studio.selection = nil
                    return
                }
            }
        }
        chosen = nil
        guard let model = linework else { return }
        var selected: PartID?
        if let plant = model.plants.last(where: { simd_distance($0.xy, p) < $0.size.x / 2 }) { selected = plant.id }
        let q = kind == .ceiling ? Point2(p.x, -p.y) : p
        if selected == nil && (kind == .floor || kind == .interiors) {
            for e in model.openings {
                let v = p - e.wall.start
                let x = dot(v, e.wall.direction) - e.aperture.start
                if x >= 0 && x <= e.aperture.width
                    && simd_length(v - e.wall.direction * dot(v, e.wall.direction)) <= distance + e.wall.size.y / 2
                {
                    selected =
                        project.features.first {
                            $0.mount?.wallID == e.wall.id && $0.mount?.apertureID == e.aperture.id
                        }?.id ?? e.wall.id
                    break
                }
            }
        }
        if selected == nil {
            for path in model.paths.reversed() where path.kind == 0 || path.kind == 2 {
                let loop = model.vertices(path)
                var inside = true
                var a = loop.last!.value
                for v in loop {
                    let edge = v.value - a
                    let d = q - a
                    if edge.x * d.y - edge.y * d.x < -1e-5 {
                        inside = false
                        break
                    }
                    a = v.value
                }
                if inside {
                    selected = model.catalog[Int(path.body)].id
                    break
                }
            }
        }
        studio.selection = selected.map { Selection(id: $0) }
        if doubleClick { editSelected() }
    }
    func editSelected() {
        guard let f = studio.selected else { return }
        if let mount = f.mount, let host = project[mount.wallID] {
            studio.editor = .openings(host)
        } else if f.grade != nil {
            studio.editor = .grade(f)
        } else if f.operation.usesSketch {
            studio.editSketch()
        } else if f.component != nil {
            studio.editor = .component(f, false)
        } else {
            studio.mode = .design
            studio.fit(only: f.id)
        }
    }
}
