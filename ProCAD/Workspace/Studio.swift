import AppKit
import Combine
import UniformTypeIdentifiers
import simd

enum WorkspaceMode: String, CaseIterable {
    case design = "Design"
    case build = "Build"
    case interiors = "Interiors"
    case exterior = "Exterior"
    case landscape = "Landscape"
    case drawings = "Drawings"
    init(template: ProjectTemplate) {
        switch template {
        case .blueprint: self = .drawings
        case .interior: self = .interiors
        case .exterior: self = .exterior
        case .landscape: self = .landscape
        case .mechanical: self = .design
        }
    }
    static func workspace(for category: Category) -> WorkspaceMode {
        if category.exterior { return .exterior }
        if category.landscape { return .landscape }
        return category.interior ? .interiors : .build
    }
}
enum Editor: Identifiable {
    case sketch(Feature)
    case combine(Operation)
    case plan(PlanDrawing)
    case material, photo, group, recovery, export
    case review(ReviewTool)
    case lookbook, cabinetry, commands, guide
    case bore(Feature)
    case component(Feature, Bool)
    case openings(Feature)
    case levels, takeoff, sheet, tallyReport
    case traceBuild(DrawingPage, TallyItem)
    case site(SiteTool)
    case grade(Feature?)
    var id: String {
        switch self {
        case .sketch: "Sketch"
        case .combine: "Combine"
        case .plan: "Plan"
        case .material: "Material"
        case .photo: "Photo"
        case .group: "Group"
        case .recovery: "Recovery"
        case .export: "Export"
        case .review: "Review"
        case .bore: "Bore"
        case .lookbook: "Lookbook"
        case .commands: "Commands"
        case .guide: "Field Guide"
        case .cabinetry: "Cabinetry"
        case .component: "Component"
        case .openings: "Openings"
        case .levels: "Levels"
        case .takeoff: "Takeoff"
        case .sheet: "Sheet"
        case .tallyReport: "2D takeoff"
        case .traceBuild: "Build from 2D takeoff"
        case .site(let tool): tool.rawValue
        case .grade: "Grading"
        }
    }
}

struct Revision: Sendable {
    var project: Project
    var scene: KernelScene
    var selection: Selection?
}

@MainActor
final class Studio: ObservableObject {
    let motion = CameraMotion()
    weak var document: ProDocument?
    var afterDismiss: (@MainActor (Studio) -> Void)?
    private(set) var appearanceRevision = 0
    @Published private(set) var project = Project() {
        didSet {
            appearanceRevision &+= 1
            document?.publish(project)
        }
    }
    @Published private(set) var scene: KernelScene?
    @Published var selection: Selection?
    @Published var settings = ViewSettings() { didSet { if motion.pose != nil { motion.pose = nil } } }
    @Published var filter: PickFilter = .body
    @Published var editor: Editor?
    @Published var problem: String?
    @Published var status = "Ready"
    @Published private(set) var busy = false
    @Published var showBrowser = true
    @Published var showInspector = true
    @Published private(set) var isolation = Set<PartID>()
    @Published var measuring = false
    @Published var measurePoints: [Point3] = []
    @Published var viewportSize = CGSize(width: 850, height: 640)
    @Published var walk: WalkSession?
    @Published var openingID: UUID?
    private var pendingWalk = false
    @Published var device: VisionDevice? {
        didSet { if pendingWalk && device != nil { beginWalk() } }
    }
    @Published var title = "Untitled"
    @Published var historyMode = false
    @Published var mode = WorkspaceMode.design
    @Published var drawingKind: DrawingKind?
    @Published var drawingLevel: PartID?
    @Published var requestedTrace: TallyKind?
    @Published var splitPlan = false
    @Published var trackPlan = true
    var buildMode: Bool { mode != .design }
    private var buildTask: Task<Void, Never>?
    private var token: CancelToken?
    private let worker = Regeneration()
    let recoveryID = UUID()
    private var checkpoint: Task<Void, Never>?
    private var revision: UInt64 = 0
    private var didFit = false
    var undoManager: UndoManager? { document?.undoManager }
    var selected: Feature? { selection.flatMap { project[$0.id] } }
    var body: PCBody? { selection.flatMap { scene?.body($0.id) } }
    var displayed: Project {
        if isolation.isEmpty { return project }
        var value = project
        for i in value.features.indices { value.features[i].visible = isolation.contains(value.features[i].id) }
        return value
    }
    var bounds: Extents { Extents(scene: scene, project: displayed) }
    func isolate(_ ids: Set<PartID>) {
        isolation = ids
        selection = nil
        settings.section = nil
        if mode == .interiors { settings.camera.look(.iso) }
        fit()
    }
    var aspect: Double { viewportSize.width / max(1, viewportSize.height) }
    var renderInput: RenderInput? {
        scene.map { RenderInput(scene: $0, project: displayed, settings: settings, selection: selection) }
    }
    var current: Revision? { scene.map { Revision(project: project, scene: $0, selection: selection) } }

    func start(_ project: Project, loaded: KernelScene? = nil) {
        cancel()
        drawingKind = nil
        drawingLevel = nil
        requestedTrace = nil
        let categories = Set(project.features.compactMap { $0.component?.category })
        splitPlan = project.drawings?.liveBlueprint == true
        trackPlan = true
        if splitPlan {
            showBrowser = false
            showInspector = true
            drawingKind = .floor
        }
        if splitPlan || (project.tracing != nil && project.features.isEmpty) {
            mode = .drawings
        } else if let template = project.template {
            mode = WorkspaceMode(template: template)
        } else if categories.contains(where: \.exterior) {
            mode = .exterior
        } else if categories.contains(where: \.landscape) {
            mode = .landscape
        } else if categories.contains(where: \.interior) {
            mode = .interiors
        } else {
            mode = project.building != nil ? .build : .design
        }
        settings = ViewSettings()
        if let loaded {
            install(Revision(project: project, scene: loaded))
            initialCamera()
        } else {
            apply(project, label: "Open model", fit: true, initial: true)
        }
    }
    func cancel() {
        revision &+= 1
        token?.cancel()
        buildTask?.cancel()
        buildTask = nil
        token = nil
        busy = false
    }
    func stopEdit() {
        guard busy, scene != nil, buildTask != nil else { return }
        cancel()
        status = "Canceled · previous model retained"
    }
    var canStop: Bool { busy && buildTask != nil && scene != nil }
    func close() {
        openingID = nil
        walk?.close()
        cancel()
        checkpoint?.cancel()
        do { try Recovery.shared.discard(recoveryID) } catch {
            NSLog("ProCAD recovery copy retained. %@", error.localizedDescription)
        }
    }
    func notifyChange() {
        checkpoint?.cancel()
        let value = project
        let id = recoveryID
        checkpoint = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            Recovery.shared.checkpoint(value, id: id) { [weak self] message in
                Task { @MainActor in self?.problem = message }
            }
        }
    }
    private func install(_ r: Revision) {
        isolation = []
        project = r.project
        scene = r.scene
        if let walk {
            if r.scene !== walk.scene { walk.close() } else { walk.accept(r.project) }
        }
        selection = r.selection
        measurePoints = []
        problem = nil
        title = document?.fileURL?.deletingPathExtension().lastPathComponent ?? project.name
        if let section = settings.section {
            settings.section = min(max(section, bounds.lo.z), bounds.hi.z)
        }
    }
    private func remember(_ prior: Revision, label: String) {
        guard let manager = undoManager else { return }
        let bytes = max(1, Int(prior.scene.view.bytes))
        manager.levelsOfUndo = min(60, max(2, 256 * 1024 * 1024 / bytes))
        // A completed revision is one user operation. AppKit can deliver
        // several asynchronous edits in a single event. Keep each distinct,
        // while respecting an existing group and automatic undo/redo groups.
        let ownsGroup = !manager.isUndoing && !manager.isRedoing && manager.groupingLevel == 0
        let previous = manager.groupsByEvent
        if ownsGroup {
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
        }
        defer {
            if ownsGroup {
                manager.endUndoGrouping()
                manager.groupsByEvent = previous
            }
        }
        manager.registerUndo(withTarget: self) { target in
            target.cancel()
            if let current = target.current { target.remember(current, label: label) }
            target.install(prior)
            target.status = label
            target.notifyChange()
        }
        manager.setActionName(label)
    }

    func apply(
        _ proposed: Project, label: String, selecting id: PartID? = nil, fit: Bool = false,
        initial: Bool = false, dismiss: Bool = false, walkAfter: Bool = false
    ) {
        guard !busy else { return }
        let candidate: Project
        do {
            candidate = initial ? proposed : try proposed.updatingMounts(from: project)
        } catch {
            problem = error.localizedDescription
            return
        }
        cancel()
        let generation = revision
        let old = current
        let prior = scene
        let token = CancelToken()
        self.token = token
        busy = true
        problem = nil
        status = "Regenerating…"
        buildTask = Task { [weak self, worker] in
            do {
                let result = try await worker.build(candidate, previous: prior, token: token)
                guard let self, self.revision == generation, !Task.isCancelled else { return }
                if let old, !initial { self.remember(old, label: label) }
                self.install(Revision(project: candidate, scene: result, selection: id.map { Selection(id: $0) }))
                if initial {
                    self.initialCamera()
                } else if (fit || old == nil) && !(self.splitPlan && self.mode == .drawings) {
                    self.fit()
                }
                if walkAfter { self.afterDismiss = { $0.beginWalk() } }
                if dismiss { self.editor = nil }
                self.status = initial ? "Ready" : label
                self.busy = false
                self.token = nil
                if !initial { self.notifyChange() }
            } catch {
                guard let self, self.revision == generation, !Task.isCancelled else { return }
                self.problem = error.localizedDescription
                self.status = initial ? "Model failed to load" : "Edit rejected · previous model retained"
                self.busy = false
                self.token = nil
            }
        }
    }

    /// Appearance-only edits share the complete immutable kernel snapshot.
    func restyle(_ value: Project, label: String, dismiss: Bool = false) {
        guard let old = current, !busy, project != value else {
            if dismiss { editor = nil }
            return
        }
        do { try value.validate() } catch {
            problem = error.localizedDescription
            return
        }
        remember(old, label: label)
        isolation = []
        project = value
        walk?.accept(value)
        if dismiss { editor = nil }
        status = label
        notifyChange()
    }
    func edit(_ f: Feature, label: String = "Edit feature", dismiss: Bool = false) {
        var next = project
        let index = next.features.firstIndex { $0.id == f.id }
        if let index { next.features[index] = f } else { next.features.append(f) }
        if next == project {
            if dismiss { editor = nil }
            return
        }
        apply(next, label: label, selecting: f.id, fit: index == nil, dismiss: dismiss)
    }
    func appearance(_ id: PartID, label: String, dismiss: Bool = false, _ change: (inout Feature) -> Void) {
        guard let i = project.features.firstIndex(where: { $0.id == id }) else { return }
        var next = project
        change(&next.features[i])
        restyle(next, label: label, dismiss: dismiss)
    }
    func create(_ op: Operation) {
        guard !busy else { return }
        if let kind = op.constructionKind {
            construction(kind)
            return
        }
        if op.isBoolean {
            editor = .combine(op)
            return
        }
        if op.usesSketch {
            var f = Feature.make(op)
            if let selected, selected.operation.usesSketch {
                f.profile = scene?.solved(selected.id) ?? selected.profile
                f.constraints = selected.constraints
                f.origin = selected.origin
                f.group = selected.group
            }
            editor = .sketch(f)
            return
        }
        if let selected, selected.component == nil,
            selected.operation.isBlockFamily && [.fillet, .chamfer, .shell].contains(op)
        {
            changeBlock(to: op)
            return
        }
        var f = Feature.make(op)
        let number = project.features.lazy.filter { $0.operation == op }.count + 1
        f.name = "\(op.title) \(number)"
        if project.visibleCount > 0 {
            f.origin.x = bounds.hi.x + f.size.x * 0.5 + 10
            f.origin.y = bounds.center.y
        }
        edit(f, label: "Add \(op.title)")
    }
    func changeBlock(to op: Operation) {
        guard var f = selected, f.component == nil, f.operation.isBlockFamily, op.isBlockFamily, f.operation != op
        else { return }
        f.operation = op
        if op != .block { f.downlight = nil }
        let small = min(f.size.x, f.size.y, f.size.z)
        f.parameter = op == .block ? 0 : min(small * 0.2, Feature.make(op).parameter)
        edit(f, label: op.title)
    }
    func editSketch() {
        guard var f = selected, f.operation.usesSketch else { return }
        f.profile = scene?.solved(f.id) ?? f.profile
        editor = .sketch(f)
    }
    func duplicate() {
        guard var f = selected, !f.operation.isBoolean, let b = body else { return }
        guard f.mount == nil else {
            problem = "Use the door or window tool to add another opening."
            return
        }
        f.id = .random(in: 1...9_007_199_254_740_991)
        f.name = String(f.name.prefix(248)) + " copy"
        f.origin.x += b.maxPoint.x - b.minPoint.x + 5
        edit(f, label: "Duplicate body")
    }
    func remove() {
        guard let f = selected else { return }
        if mode == .drawings {
            if let group = f.group, project.groups.contains(where: { $0.id == group && $0.fixture == true }) {
                var next = project
                next.features.removeAll { $0.group == group }
                next.groups.removeAll { $0.id == group }
                apply(next, label: "Remove furniture")
                return
            }
            if let mount = f.mount, var wall = project[mount.wallID] {
                wall.component?.openings.removeAll { $0.id == mount.apertureID }
                edit(wall, label: "Remove opening")
                return
            }
        }
        if let user = project.features.first(where: { $0.inputs.contains(f.id) }) {
            problem = "Remove \(user.name) first. It depends on \(f.name)."
            return
        }
        var next = project
        next.features.removeAll { $0.id == f.id }
        for i in next.features.indices where f.inputs.contains(next.features[i].id) {
            next.features[i].visible = !next.features.contains { $0.inputs.contains(next.features[i].id) }
        }
        apply(next, label: "Delete \(f.name)")
    }
    func combine(_ op: Operation, _ a: PartID, _ b: PartID) {
        guard op.isBoolean, let left = project[a], project[b] != nil, a != b else { return }
        var next = project
        let output = Feature(name: op.title, operation: op, left: a, right: b, group: left.group, finish: left.finish)
        for i in next.features.indices where [a, b].contains(next.features[i].id) { next.features[i].visible = false }
        next.features.append(output)
        apply(next, label: op.title, selecting: output.id, fit: true, dismiss: true)
    }
    func setViewport(_ size: CGSize) {
        guard size.width > 1, size.height > 1, size != viewportSize else { return }
        viewportSize = size
        if splitPlan && mode == .drawings {
            if trackPlan { fitPlan() }
        } else if !didFit && scene != nil {
            initialCamera()
            didFit = true
        }
    }
    private func initialCamera() {
        if splitPlan && mode == .drawings {
            preparePlanView()
        } else if let template = project.template, template != .mechanical && project.features.isEmpty {
            settings = ViewSettings()
            settings.camera.fit(Extents(lo: Point3(-4500, -3000, 0), hi: Point3(4500, 3000, 2700)), aspect: aspect)
        } else if project.template == .landscape {
            settings.style = .photograph
            settings.camera.elevation = 0.92
            fit()
        } else if mode == .interiors {
            settings = ViewSettings.presentation(bounds: bounds, aspect: aspect)
            if project.template == .interior {
                settings.backdrop = .midnight
                fit()
            }
        } else if mode == .exterior || mode == .landscape {
            settings = .exterior(bounds: bounds, aspect: aspect)
            if project.template == .exterior {
                settings.backdrop = .midnight
                fit()
            }
        } else {
            fit()
        }
    }
    func preparePlanView() {
        settings.style = .photograph
        settings.backdrop = .midnight
        settings.camera = Camera(azimuth: -1.08, elevation: 0.88, perspective: false)
        settings.section = nil
        settings.grid = true
        settings.room = nil
        settings.sunRotation = 45
        settings.exposure = 1.05
        measuring = false
        filter = .body
        trackPlan = true
        fitPlan()
    }
    func fitPlan() {
        var extents = bounds
        if project.visibleCount == 0 {
            extents = Extents(lo: Point3(-7000, -5000, 0), hi: Point3(7000, 5000, 2700))
        } else if project.drawings?.liveBlueprint == true && project.features.count < 5 {
            let c = extents.center
            let pad = Point3(4500, 3500, 1350)
            extents = Extents(lo: simd_min(extents.lo, c - pad), hi: simd_max(extents.hi, c + pad))
        }
        settings.camera.fit(extents, aspect: aspect)
    }
    func fit(only id: PartID? = nil) {
        let extents = Extents(scene: scene, project: displayed, only: id)
        settings.camera.fit(extents, aspect: aspect)
    }
    func angle(_ preset: Angle) {
        settings.camera.look(preset)
        fit()
    }
    func setMeasure(_ enabled: Bool) {
        measuring = enabled
        measurePoints = []
        filter = enabled ? .vertex : .body
        status = enabled ? "Pick two vertices to measure" : "Ready"
    }
    func select(at p: CGPoint, size: CGSize) {
        let (origin, direction) = settings.camera.ray(at: p, size: size, bounds: bounds)
        let hit = scene?.pick(
            project: displayed, origin: origin, direction: direction,
            radius: 9 * settings.camera.span / max(size.height, 1),
            maxZ: settings.section ?? .infinity, filter: measuring ? .vertex : filter)
        selection = hit
        if measuring, let hit, let body, hit.element < Int(body.cornerCount) {
            if measurePoints.count >= 2 { measurePoints = [] }
            measurePoints.append(body.corners[hit.element].value)
            status = measurePoints.count == 2 ? "Distance measured" : "Pick a second vertex"
        }
    }
    func importPlan() {
        guard !busy, editor == nil else { return }
        if let url = Self.choosePlan() { loadPlan(url) }
    }
    static func choosePlan() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, .png, .jpeg, .tiff, UTType(filenameExtension: "dxf") ?? .data]
        panel.prompt = "Review plan"
        return panel.runModal() == .OK ? panel.url : nil
    }
    func loadPlan(_ url: URL, page: Int = 1) {
        importWork(
            "Reading plan…",
            load: {
                var drawing = try PlanDrawing.read(url: url, page: page)
                drawing.sourceURL = url
                return drawing
            },
            accept: { model, drawing in model.editor = .plan(drawing) })
    }

    private func importWork<T: Sendable>(
        _ message: String, load: @escaping @Sendable () throws -> T,
        accept: @escaping @MainActor (Studio, T) -> Void
    ) {
        cancel()
        let generation = revision
        busy = true
        status = message
        problem = nil
        buildTask = Task { [weak self] in
            let job = Task.detached(priority: .userInitiated, operation: load)
            do {
                let value = try await withTaskCancellationHandler {
                    try await job.value
                } onCancel: {
                    job.cancel()
                }
                guard let self, self.revision == generation, !Task.isCancelled else { return }
                self.busy = false
                self.status = "Ready"
                accept(self, value)
            } catch {
                guard let self, self.revision == generation, !Task.isCancelled else { return }
                self.busy = false
                self.problem = error.localizedDescription
                self.status = "Import rejected"
            }
        }
    }

    var canWalk: Bool { !busy && scene != nil && device != nil && !WalkPlan.levels(in: project).isEmpty }
    func beginWalk() {
        guard let scene, !busy else { return }
        guard let device else {
            pendingWalk = true
            return
        }
        pendingWalk = false
        do {
            let tour = try WalkSession(
                project: project, scene: scene, device: device, preferred: selected?.component?.level)
            tour.owner = self
            walk = tour
        } catch { problem = error.localizedDescription }
    }
    func buildPlan(_ proposal: Project, walkAfter: Bool = false) {
        if project.features.isEmpty && project.tracing == nil && project.drawings == nil {
            mode = proposal.tracing != nil && proposal.features.isEmpty ? .drawings : .build
            apply(proposal, label: "Import construction plan", fit: true, dismiss: true, walkAfter: walkAfter)
        } else {
            cancel()
            let generation = revision
            let flag = CancelToken()
            busy = true
            token = flag
            buildTask = Task { [weak self, worker] in
                do {
                    let model = try await worker.build(proposal, previous: nil, token: flag)
                    guard let self, self.revision == generation, !Task.isCancelled else { return }
                    self.busy = false
                    self.token = nil
                    self.editor = nil
                    ProDocument.present(proposal, scene: model, edited: true, walkAfter: walkAfter)
                } catch {
                    guard let self, self.revision == generation, !Task.isCancelled else { return }
                    self.busy = false
                    self.token = nil
                    self.problem = error.localizedDescription
                }
            }
        }
    }
}

extension Studio {
    func construction(_ category: Category, array: Bool = false) {
        if category == .terrain {
            editor = .grade(nil)
            return
        }
        let levels = project.building?.levels ?? Building().levels
        let base = levels.first { $0.id == selected?.component?.level } ?? levels[0]
        var part = Feature.part(category, level: base)
        if project.visibleCount > 0 {
            part.origin.x = bounds.hi.x + part.size.x / 2 + 500
            part.origin.y = bounds.center.y
        }
        editor = .component(part, array)
    }
    func putComponents(_ members: [Feature], level: Level) {
        guard let first = members.first else { return }
        var proposal = project
        if proposal.building == nil { proposal.building = Building(levels: [level]) }
        for part in members { proposal.put(part) }
        apply(
            proposal, label: members.count == 1 ? "Edit component" : "Add framing", selecting: first.id,
            fit: project[first.id] == nil, dismiss: true)
    }
}

extension Studio {
    func importCAD() {
        guard !busy, editor == nil else { return }
        let panel = NSOpenPanel()
        panel.message =
            "Import one vertical prism as an editable extrusion. STL coordinates are read as millimeters and facets stay straight. STEP requires a single faceted B-Rep in mm."
        panel.allowedContentTypes = ["stl", "step", "stp"].compactMap { UTType(filenameExtension: $0) }
        panel.prompt = "Import part"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let format: CADFormat = url.pathExtension.lowercased() == "stl" ? .stl : .step
        importWork(
            "Checking solid boundary…",
            load: {
                let data = try Folio.read(url, limit: 16 * 1024 * 1024)
                return try Feature.importPrism(
                    data, format: format, name: url.deletingPathExtension().lastPathComponent)
            },
            accept: { model, feature in
                model.edit(feature, label: format == .stl ? "Imported faceted prism · mm" : "Imported STEP prism")
            })
    }
}
