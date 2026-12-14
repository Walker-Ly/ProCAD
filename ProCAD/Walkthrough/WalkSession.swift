import AppKit
import Combine
import Metal
import simd

enum FinishScope: String, CaseIterable, Identifiable {
    case one = "Part"
    case assembly = "Group"
    case kind = "All"
    var id: String { rawValue }
}

enum WalkControl: Hashable {
    case forward, backward, left, right, turnLeft, turnRight, lookUp, lookDown
}

@MainActor final class WalkMotion: ObservableObject {
    @Published var pose: WalkPose
    @Published var moving = false
    @Published var route: [Point2] = []
    @Published private(set) var tour: ClientRoute?
    @Published private(set) var elapsed = 0.0
    @Published private(set) var paused = false
    var search: Task<Void, Never>?
    var inMotion: Bool { !held.isEmpty || !route.isEmpty || (tour != nil && !paused) }
    func stopRoute() {
        search?.cancel()
        search = nil
        if !route.isEmpty || tour != nil {
            route = []
            tour = nil
            paused = false
            updateClock?()
            rest()
        }
    }
    func play(_ program: ClientRoute) {
        halt()
        elapsed = 0
        paused = false
        tour = program
        pose = program.pose(at: 0)
        begin()
        refresh?()
        updateClock?()
    }
    func advance(_ seconds: Double) {
        guard let tour, !paused else { return }
        elapsed = min(tour.duration, elapsed + max(0, min(seconds, 0.1)))
        pose = tour.pose(at: elapsed)
        refresh?()
        if elapsed >= tour.duration { stopRoute() }
    }
    func pauseOrResume() {
        guard tour != nil else { return }
        paused.toggle()
        if paused { rest() } else { begin() }
        updateClock?()
    }
    func follow(_ path: [Point2]) {
        guard held.isEmpty, !path.isEmpty else { return }
        route = path
        begin()
        updateClock?()
    }
    private(set) var held = Set<WalkControl>()
    var sprint = false
    var updateClock: (() -> Void)?
    var refresh: (() -> Void)?
    private var settling: Task<Void, Never>?
    init(_ pose: WalkPose) { self.pose = pose }
    func set(_ control: WalkControl, down: Bool) {
        if down {
            stopRoute()
            held.insert(control)
        } else {
            held.remove(control)
        }
        updateClock?()
        if held.isEmpty { rest() } else { begin() }
    }
    func begin() {
        settling?.cancel()
        if !moving { moving = true }
    }
    func rest() {
        settling?.cancel()
        guard !inMotion else { return }
        settling = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            self?.moving = false
            self?.refresh?()
        }
    }
    func halt() {
        stopRoute()
        held.removeAll()
        sprint = false
        updateClock?()
        rest()
    }
    func replace(_ p: WalkPose) {
        stopRoute()
        begin()
        pose = p
        refresh?()
        rest()
    }
    func detach() {
        halt()
        settling?.cancel()
        refresh = nil
        updateClock = nil
    }
}

/// A is a read-only reference. B is always the document's live appearance.
/// Every finish change is a normal undoable edit, eligible for recovery.
@MainActor final class WalkSession: ObservableObject {
    weak var owner: Studio?
    let scene: KernelScene
    let device: VisionDevice
    let entry: Project
    let motion: WalkMotion
    let radiance = Radiance()
    @Published private(set) var project: Project
    @Published private(set) var plan: WalkPlan
    @Published private(set) var reference: Project
    @Published private(set) var quote: FinishComparison
    @Published private(set) var revision = 0
    @Published private(set) var selected: PartID?
    @Published private(set) var aID: UUID?
    @Published private(set) var bID: UUID?
    @Published private(set) var showingA = false
    @Published var showMap = true
    @Published var showPalette = true
    @Published var showControls = true
    @Published var collisions = true
    @Published var scope = FinishScope.kind
    @Published var speed = 1450.0
    @Published var sunRotation = 0.0 { didSet { refresh() } }
    @Published var mood = LightMood.daylight { didSet { refresh() } }
    @Published var exposure = 1.05 { didSet { refresh() } }
    @Published var ceiling = true { didSet { refresh() } }
    @Published var backdrop = Backdrop.garden { didSet { refresh() } }
    @Published var refined = true { didSet { refresh() } }
    @Published var message: String?
    @Published var panel: Panel? { didSet { if panel != nil { motion.halt() } } }
    private var notification: Task<Void, Never>?
    private var optionCommit = false

    enum Panel: String, Identifiable {
        case cost, saveLook, saveView, snapshot, tour
        var id: String { rawValue }
    }
    init(project: Project, scene: KernelScene, device: VisionDevice, preferred: PartID? = nil) throws {
        entry = project
        self.project = project
        reference = project
        self.scene = scene
        self.device = device
        let levels = WalkPlan.levels(in: project)
        guard let l = levels.first(where: { $0.id == preferred }) ?? levels.first else {
            throw CADFailure(
                "A walkthrough needs a visible wall, slab or finish floor. Import a plan or open the kitchen showroom.")
        }
        var map = try WalkPlan(project: project, scene: scene, level: l)
        let pose: WalkPose
        if let bookmark = project.stations?.first(where: { $0.level == l.id }),
            let saved = try? WalkPlan(project: project, scene: scene, level: l, eyeHeight: bookmark.eye),
            saved.allows(bookmark.position)
        {
            map = saved
            pose = bookmark.pose
        } else {
            pose = try map.start()
        }
        plan = map
        motion = WalkMotion(pose)
        quote = FinishComparison(a: project, b: project, scene: scene)
        refined = device.gpu.supportsRaytracing
        if project.features.contains(where: { $0.component?.category.roof == true }) {
            sunRotation = 54
            exposure = 1.16
        }
        selected =
            project.features.first(where: {
                $0.visible && $0.component?.level == l.id && $0.component?.category == .counter
            })?.id
            ?? project.features.first(where: {
                $0.visible && $0.component?.level == l.id && $0.component?.category == .wall
            })?.id
            ?? project.features.first(where: { $0.visible && $0.component?.level == l.id })?.id
    }

    var current: Project { showingA ? reference : project }
    var options: [Look] { project.looks ?? [] }
    var aName: String { options.first(where: { $0.id == aID })?.name ?? "On entry" }
    var bName: String { options.first(where: { $0.id == bID })?.name ?? "Live finishes" }
    var levels: [Level] { WalkPlan.levels(in: current) }
    var stations: [ViewStation] { project.stations ?? [] }
    var part: Feature? { selected.flatMap { project[$0] } }
    var groupTitle: String? { project.groups.first { $0.id == part?.group }?.name }
    var activeScope: Category? { part?.component?.category.finishScope }
    var categories: [Category] {
        let used = Set(
            project.features.compactMap { f -> Category? in
                guard f.visible && f.component?.level == plan.level.id else { return nil }
                return f.component?.category.finishScope
            })
        return Category.allCases.filter(used.contains)
    }
    var targets: [Int] {
        guard let part else { return [] }
        let category = part.component?.category.finishScope
        let hasFloors = project.flooredLevels.contains(plan.level.id)
        return project.features.indices.filter { i in
            let f = project.features[i]
            if scope == .one || category == nil { return f.id == part.id }
            guard f.visible, f.component?.level == plan.level.id, f.component?.category.finishScope == category else {
                return false
            }
            if scope == .assembly && f.group != part.group { return false }
            if hasFloors && f.component?.category == .slab { return false }
            return true
        }
    }
    var camera: Camera { Camera.walking(motion.pose, level: plan.eyeLevel(at: motion.pose.position)) }
    var renderInput: RenderInput {
        var settings = ViewSettings()
        settings.style = .photograph
        settings.mood = mood
        settings.sunRotation = sunRotation
        settings.exposure = exposure
        settings.grid = false
        settings.backdrop = backdrop
        settings.camera = camera
        settings.room = RoomPreview(plan: plan, canopy: ceiling)
        return RenderInput(scene: scene, project: current, settings: settings, interactive: motion.moving)
    }
    func matchingViews() throws -> [RenderInput] {
        let camera = renderInput.settings
        return try [reference, project].map { value in
            let candidate = try WalkPlan(
                project: value, scene: scene, level: plan.level, eyeHeight: motion.pose.eyeHeight)
            try check(candidate.allows(motion.pose.position), "Choose a saved location that is clear in both options.")
            try check(
                candidate.eyeLevel(at: motion.pose.position).elevation
                    == plan.eyeLevel(at: motion.pose.position).elevation,
                "Compare views on the same grade.")
            var settings = camera
            settings.room = RoomPreview(plan: candidate, canopy: ceiling)
            return RenderInput(scene: scene, project: value, settings: settings)
        }
    }
    private func refresh() {
        revision &+= 1
        motion.refresh?()
    }
    func tell(_ text: String) {
        message = text
        notification?.cancel()
        notification = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            self?.message = nil
        }
    }

    private func commit(_ candidate: Project, _ label: String) {
        do { try candidate.validate() } catch {
            tell(error.localizedDescription)
            return
        }
        if let owner {
            optionCommit = true
            owner.restyle(candidate, label: label)
            optionCommit = false
        } else {
            accept(candidate)
        }
    }
    /// Also receives replacements made by AppKit undo and redo.
    func accept(_ value: Project) {
        if !optionCommit { bID = nil }
        let previous = current
        let changedVisibility = !project.features.elementsEqual(
            value.features, by: { $0.id == $1.id && $0.visible == $1.visible })
        project = value
        if let id = aID, !options.contains(where: { $0.id == id }) { aID = nil }
        if let id = bID, !options.contains(where: { $0.id == id }) { bID = nil }
        if changedVisibility { showingA = false }
        updateReference()
        if visibilityDiffers(previous, current) {
            do { replacePlan(try checkedPlan(in: current)) } catch {
                // External undo may remove the last accessible level.
                motion.halt()
                if let owner {
                    close()
                    owner.problem = error.localizedDescription
                } else {
                    tell(error.localizedDescription)
                }
                return
            }
        }
        refresh()
    }
    private func updateReference() {
        // An entry image can have been undone on B. A owns its original
        // asset table. A saved look instead belongs to the current revision.
        reference = options.first(where: { $0.id == aID })?.apply(to: project) ?? entry
        quote = FinishComparison(a: reference, b: project, scene: scene)
    }
    private func visibilityDiffers(_ a: Project, _ b: Project) -> Bool {
        !a.features.elementsEqual(b.features, by: { $0.id == $1.id && $0.visible == $1.visible })
    }
    private func checkedPlan(in candidate: Project) throws -> (WalkPlan, WalkPose) {
        let available = WalkPlan.levels(in: candidate)
        guard let level = available.first(where: { $0.id == plan.level.id }) ?? available.first else {
            throw CADFailure("This option has no visible walkable level.")
        }
        var pose = motion.pose
        let next = try WalkPlan(project: candidate, scene: scene, level: level, eyeHeight: pose.eyeHeight)
        if !next.allows(pose.position) {
            let unobstructed = try next.start()
            pose.position = unobstructed.position
            pose.yaw = unobstructed.yaw
            pose.pitch = unobstructed.pitch
        }
        return (next, pose)
    }
    private func replacePlan(_ value: (WalkPlan, WalkPose)) {
        motion.halt()
        plan = value.0
        motion.replace(value.1)
        if part?.visible != true || part?.component?.level != plan.level.id {
            if let category = categories.first { choose(category) } else { selected = nil }
        }
    }
    func setReference(_ id: UUID?) {
        let value = options.first(where: { $0.id == id })?.apply(to: project) ?? entry
        if showingA && visibilityDiffers(reference, value) {
            do { replacePlan(try checkedPlan(in: value)) } catch {
                tell(error.localizedDescription)
                return
            }
        }
        aID = id
        updateReference()
        refresh()
    }
    func setAlternative(_ id: UUID?) {
        let chosen = id.flatMap { key in options.first(where: { $0.id == key }) }
        var next = (chosen ?? Look("On entry", project: entry)).apply(to: project)
        if chosen == nil {
            let ids = Set(next.features.compactMap { $0.finish.sampleID })
            let missing = (entry.samples ?? []).filter { sample in
                ids.contains(sample.id) && !(next.samples ?? []).contains(where: { $0.id == sample.id })
            }
            if !missing.isEmpty { next.samples = (next.samples ?? []) + missing }
        }
        do {
            try next.validate()
            if visibilityDiffers(current, next) { _ = try checkedPlan(in: next) }
        } catch {
            tell(error.localizedDescription)
            return
        }
        if showingA { show(false) }
        bID = id
        commit(next, "Change walkthrough option")
    }
    func show(_ reference: Bool) {
        if reference == showingA { return }
        if visibilityDiffers(project, self.reference) {
            do { replacePlan(try checkedPlan(in: reference ? self.reference : project)) } catch {
                tell(error.localizedDescription)
                return
            }
        }
        showingA = reference
        refresh()
    }
    func choose(_ category: Category) {
        let hasFloor = project.flooredLevels.contains(plan.level.id)
        selected =
            project.features.first { f in
                guard f.visible && f.component?.level == plan.level.id else { return false }
                if hasFloor && f.component?.category == .slab { return false }
                return f.component?.category.finishScope == category
            }?.id
        scope = .kind
    }
    func pick(_ point: CGPoint, size: CGSize) {
        guard !showingA else {
            tell("Switch to B to change a finish.")
            return
        }
        let (o, d) = camera.ray(at: point, size: size, bounds: Extents(scene: scene, project: current))
        guard let hit = scene.pick(project: current, origin: o, direction: d, radius: 0, maxZ: .infinity, filter: .body)
        else {
            tell("Click a modeled surface to change its finish.")
            return
        }
        if let f = project[hit.id], f.upholstery == true, let group = f.group {
            selected =
                project.features.first(where: { $0.group == group && $0.component?.category == .furniture })?.id
                ?? hit.id
        } else {
            selected = hit.id
        }
        scope = .one
        showPalette = true
    }
    func apply(_ finish: Finish) {
        guard !showingA else { return }
        let ids = targets
        guard !ids.isEmpty else {
            tell("Choose a visible part or a finish group first.")
            return
        }
        var value = project
        for i in project.finishTargets(ids) { value.features[i].finish = finish }
        bID = nil
        commit(value, "Apply \(finish.name)")
    }
    func importSurface(_ sample: SurfaceSample) throws {
        var value = project
        let ids = targets
        try check(!ids.isEmpty && !showingA, "Choose a live surface first.")
        value.samples = (value.samples ?? []) + [sample]
        for i in project.finishTargets(ids) { value.features[i].finish = sample.finish() }
        try value.validate()
        bID = nil
        commit(value, "Add " + sample.name)
        if let key = activeScope {
            tell("Sample applied. Open costs to set its price for " + key.rawValue.lowercased() + ".")
        }
    }
    func saveLook(_ name: String) throws {
        var next = project
        try next.capture(name)
        bID = next.looks?.last?.id
        commit(next, "Save finish option")
    }
    func setPriceBook(_ book: FinishPricing) {
        var next = project
        next.finishBook = book
        commit(next, "Edit finish prices")
    }
    func saveStation(_ name: String) throws {
        var next = project
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try check(
            !label.isEmpty && label.count <= 80 && stations.count < 64,
            "Use a name up to 80 characters. Up to 64 viewpoints are supported.")
        try check(
            !stations.contains { $0.name.caseInsensitiveCompare(label) == .orderedSame },
            "Choose a unique viewpoint name.")
        next.stations = stations + [ViewStation(name: label, level: plan.level.id, pose: motion.pose)]
        commit(next, "Save walkthrough viewpoint")
    }
    func removeStation(_ station: ViewStation) {
        var next = project
        next.stations = stations.filter { $0.id != station.id }
        commit(next, "Remove viewpoint")
    }
    func visit(_ station: ViewStation) {
        guard let l = levels.first(where: { $0.id == station.level }) else {
            tell("The saved level is hidden or removed.")
            return
        }
        do {
            let next = try WalkPlan(project: current, scene: scene, level: l, eyeHeight: station.eye)
            guard next.allows(station.position) else {
                tell("The model now blocks this viewpoint. Choose another.")
                return
            }
            plan = next
            motion.replace(station.pose)
            refresh()
        } catch { tell(error.localizedDescription) }
    }
    func setEye(_ height: Double) {
        do {
            let next = try WalkPlan(project: current, scene: scene, level: plan.level, eyeHeight: height)
            guard !collisions || next.allows(motion.pose.position) else {
                tell("Move away from the obstruction first.")
                return
            }
            var pose = motion.pose
            pose.eyeHeight = height
            plan = next
            motion.replace(pose)
            refresh()
        } catch { tell(error.localizedDescription) }
    }
    func setFOV(_ value: Double) {
        var pose = motion.pose
        pose.fieldOfView = min(90, max(38, value))
        motion.replace(pose)
    }
    func jump(level: Level, keep: Bool = false) {
        do {
            let next = try WalkPlan(project: current, scene: scene, level: level, eyeHeight: motion.pose.eyeHeight)
            var pose = motion.pose
            if !keep || !next.allows(pose.position) {
                let start = try next.start()
                pose.position = start.position
                pose.yaw = start.yaw
                pose.pitch = start.pitch
            }
            plan = next
            motion.replace(pose)
            if part?.component?.level != level.id { choose(.wall) }
            refresh()
        } catch { tell(error.localizedDescription) }
    }
    func teleport(_ position: Point2) {
        guard plan.inside(position) && (!collisions || plan.allows(position)) else {
            tell("Pick a clear point on the floor.")
            return
        }
        var pose = motion.pose
        pose.position = position
        motion.replace(pose)
    }
    func walkTo(_ point: Point2) {
        guard collisions else {
            teleport(point)
            return
        }
        motion.halt()
        let p = motion.pose.position
        let layout = plan
        motion.search = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { try layout.route(from: p, to: point) }
            do {
                let path = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: {
                    worker.cancel()
                }
                try Task.checkCancellation()
                self?.motion.follow(path)
            } catch { if !Task.isCancelled { self?.tell(error.localizedDescription) } }
        }
    }
    func walkToFloor(_ p: CGPoint, size: CGSize) {
        let (origin, ray) = camera.ray(at: p, size: size, bounds: Extents(scene: scene, project: current))
        guard ray.z < -1e-6 else {
            tell("Double-click visible floor space.")
            return
        }
        let hit = scene.hitTest(
            project: current, origin: origin, direction: ray, radius: 0, maxZ: .infinity, filter: .body)
        if let hit {
            let part = current[hit.selection.id]
            guard let component = part?.component, component.category.walkSurface, component.level == plan.level.id
            else {
                tell("Double-click a floor or choose a destination on the map.")
                return
            }
        } else if plan.hasFloor {
            tell("Choose a destination on the floor.")
            return
        }
        let target = hit?.point ?? origin + ray * ((plan.level.elevation - origin.z) / ray.z)
        walkTo(Point2(target.x, target.y))
    }
    func toggleCollision() {
        motion.halt()
        if !collisions && !plan.allows(motion.pose.position) { jump(level: plan.level) }
        collisions.toggle()
    }
    func step(seconds: Double) {
        if motion.tour != nil {
            motion.advance(seconds)
            return
        }
        let held = motion.held
        if let waypoint = motion.route.first {
            let dt = min(0.1, max(seconds, 0))
            let p = motion.pose.position
            let v = waypoint - p
            let length = simd_length(v)
            if length < 0.5 {
                motion.route.removeFirst()
                if motion.route.isEmpty {
                    motion.updateClock?()
                    motion.rest()
                }
                return
            }
            let heading = atan2(v.y, v.x)
            let angle = (heading - motion.pose.yaw).remainder(dividingBy: 2 * .pi)
            var next = motion.pose
            next.look(horizontal: min(2.4 * dt, max(-2.4 * dt, angle)), vertical: 0)
            let travel = min(length, speed * dt * max(0.0, cos(angle)))
            if travel > 0.001 {
                let target = p + v * (travel / length)
                if !plan.clearPath(p, target) {
                    motion.stopRoute()
                    tell("Route stopped at an obstruction.")
                    return
                }
                next.position = target
            }
            motion.pose = next
            motion.refresh?()
            return
        }
        guard !held.isEmpty else { return }
        func axis(_ a: WalkControl, _ b: WalkControl) -> Double {
            (held.contains(a) ? 1.0 : 0.0) - (held.contains(b) ? 1 : 0)
        }
        var pose = motion.pose
        let dt = max(0, min(seconds, 0.1))
        pose.look(horizontal: axis(.turnLeft, .turnRight) * dt * 1.7, vertical: axis(.lookUp, .lookDown) * dt * 1.1)
        pose.walk(
            Point2(axis(.right, .left), axis(.forward, .backward)), seconds: dt,
            speed: speed * (motion.sprint ? 1.9 : 1), in: plan, collision: collisions)
        if pose != motion.pose {
            motion.pose = pose
            motion.refresh?()
        }
    }
    func play(_ tour: ClientRoute) {
        guard tour.plan.level.id == plan.level.id else {
            tell("Choose a route on the active level.")
            return
        }
        panel = nil
        plan = tour.plan
        motion.play(tour)
        refresh()
    }
    func look(dx: Double, dy: Double) {
        var pose = motion.pose
        pose.look(horizontal: -dx * 0.004, vertical: -dy * 0.004)
        motion.replace(pose)
    }
    func scroll(_ amount: Double) {
        var pose = motion.pose
        pose.position = plan.move(from: pose.position, by: pose.forward * amount, collision: collisions)
        motion.replace(pose)
    }
    func close() {
        motion.detach()
        owner?.walk = nil
    }
}
