import AppKit
import Combine
import simd

extension Studio {
    func togglePlan() {
        let enabled = mode != .drawings || !splitPlan
        splitPlan = enabled
        mode = .drawings
        if enabled {
            showBrowser = false
            preparePlanView()
        } else {
            showBrowser = true
        }
    }
}

struct PlanEdit {
    let project: Project
    let id: PartID
    let name: String
}

/// A single consumer evaluates transient placements against the current scene.
/// Replace the pending request on pointer motion. Never write a preview into
/// the document, undo stack, takeoff or export input.
@MainActor final class PlanPreview: ObservableObject {
    private struct Request {
        let edit: PlanEdit
        let prior: KernelScene
        let revision: Int
        let epoch: Int
    }
    @Published private(set) var display: Revision?
    @Published private(set) var warning: String?
    private var revision = -1
    private var epoch = 0
    private var next: Request?
    private var token: CancelToken?
    private var consumer: Task<Void, Never>?
    private let worker = Regeneration()

    func clear(_ message: String? = nil) {
        epoch &+= 1
        next = nil
        token?.cancel()
        if display != nil { display = nil }
        if warning != message { warning = message }
    }
    func submit(_ edit: PlanEdit, to studio: Studio) {
        guard let scene = studio.scene else {
            clear()
            return
        }
        next = Request(edit: edit, prior: scene, revision: studio.appearanceRevision, epoch: epoch)
        if consumer != nil { return }
        consumer = Task { [weak self, weak studio] in
            guard let self else { return }
            defer { self.consumer = nil }
            while self.next != nil {
                // Coalesce mouse events and give committed edits priority.
                try? await Task.sleep(for: .milliseconds(12))
                guard let studio, let item = self.next else { return }
                self.next = nil
                let token = CancelToken()
                self.token = token
                do {
                    let scene = try await self.worker.build(item.edit.project, previous: item.prior, token: token)
                    guard self.epoch == item.epoch, studio.appearanceRevision == item.revision, !studio.busy else {
                        continue
                    }
                    self.revision = item.revision
                    self.warning = nil
                    self.display = Revision(project: item.edit.project, scene: scene, selection: nil)
                } catch {
                    guard self.epoch == item.epoch && studio.appearanceRevision == item.revision else { continue }
                    self.display = nil
                    self.warning = error.localizedDescription
                }
            }
            self.token = nil
        }
    }
    func input(for studio: Studio) -> RenderInput? {
        guard studio.splitPlan, !studio.busy, revision == studio.appearanceRevision, let display else {
            return studio.renderInput
        }
        return RenderInput(
            scene: display.scene, project: display.project, settings: studio.settings, selection: nil, interactive: true
        )
    }
}

extension DraftingSession {
    var live: Bool { studio.splitPlan }
    var activeLevel: Level { level ?? fallbackLevel }
    func previewPlacement(at point: Point2?) {
        guard live, tool.placement, let point, !studio.busy, !working else {
            preview.clear()
            return
        }
        do {
            guard let edit = try placement(at: point, previewing: true) else {
                preview.clear()
                return
            }
            preview.submit(edit, to: studio)
        } catch { preview.clear(error.localizedDescription) }
    }

    func commit(at p: Point2) {
        preview.clear()
        do {
            guard let edit = try placement(at: p, previewing: false) else { return }
            let chain = tool == .wall && continuous
            if chain && chainStart == nil { chainStart = pending.first?.position }
            if chain && chainStart != p {
                pending = [DraftPin(p)]
            } else {
                pending = []
                chainStart = nil
            }
            if case .move = tool { cancel() }
            studio.apply(edit.project, label: edit.name, selecting: edit.id, fit: project.features.isEmpty)
        } catch { studio.problem = error.localizedDescription }
    }
    func placement(at point: Point2, previewing: Bool) throws -> PlanEdit? {
        let level = activeLevel
        var model = project
        if model.building == nil { model.building = Building(levels: [level]) }
        let feature: Feature
        var name = "Place " + tool.title
        switch tool {
        case .wall, .room:
            guard let start = pending.first?.position, start != point else { return nil }
            if tool == .room {
                feature = try model.placeRoom(
                    from: start, to: point, level: level, thickness: thickness, height: height, finish: finish,
                    floor: roomFloor)
            } else {
                var wall = Feature.part(.wall, level: level)
                wall.anchor(start, point)
                wall.size.y = thickness
                wall.size.z = height
                wall.finish = finish
                feature = wall
                model.put(wall)
            }
        case .opening(let type):
            guard let wall = model.closestWall(at: point, level: level.id, tolerance: wallSnap),
                !page.hidden.contains(.walls)
            else {
                throw CADFailure("Point to a visible wall on this level.")
            }
            feature = try model.placeOpening(
                type, inWall: wall.id, at: point, width: thickness, height: height, sill: sill,
                hinge: hingeAtStart, angle: swing)
        case .fixture(let kind):
            var kit = FixtureKit(level: level, kind: kind)
            kit.origin = point
            kit.size = furnitureSize
            kit.yaw = rotation
            kit.finish = finish
            let parts = try kit.parts()
            try model.addAssembly(kind.rawValue, parts, level: level)
            model.groups[model.groups.count - 1].fixture = true
            feature = model.features[model.features.count - parts.count]
        case .move(let id):
            name = "Move in plan"
            feature = try model.reposition(id, at: point, turn: 0)
            if previewing { model = try model.updatingMounts(from: project) }
        case .plant(let role):
            var f = Feature.part(role, level: level)
            f.origin = Point3(point.x, point.y, project.ground(at: point, on: level.id) ?? level.elevation)
            f.size = Point3(thickness, thickness, height)
            f.finish = finish
            model.put(f)
            feature = f
        case .surface(let role):
            var points = pending.map(\.position)
            if previewing && points.last != point && points.first != point { points.append(point) }
            if previewing && points.count < 3 { return nil }
            let f = try Feature.zone(role, level: level, points: points, depth: thickness, finish: finish)
            model.put(f)
            feature = f
        default: return nil
        }
        try check(feature.size.min() > 0, "Choose positive dimensions.")
        var visible = page
        let addedLayers = Set(model.features.dropFirst(project.features.count).map(SheetLayer.init))
        visible.hidden.removeAll { addedLayers.contains($0) }
        if visible != page {
            var pages = book
            pages.save(visible)
            model.drawings = pages
        }
        return PlanEdit(project: model, id: feature.id, name: name)
    }
    func turnSelected() {
        guard let f = studio.selected else { return }
        do {
            var proposal = project
            _ = try proposal.reposition(f.id, at: nil, turn: 90)
            studio.apply(proposal, label: "Rotate in plan", selecting: f.id)
        } catch { studio.problem = error.localizedDescription }
    }
}

extension Project {
    func fixtureGroup(_ part: Feature) -> PartID? {
        guard let group = part.group, groups.contains(where: { $0.id == group && $0.fixture == true }) else {
            return nil
        }
        return group
    }
    mutating func reposition(_ id: PartID, at target: Point2?, turn: Double) throws -> Feature {
        guard let original = self[id], !original.operation.isBoolean, original.mount == nil else {
            throw CADFailure("Choose an independent component to move.")
        }
        let group = fixtureGroup(original)
        let indices = features.indices.filter { i in
            features[i].id == id || (group != nil && features[i].group == group)
        }
        let center: Point2
        if group != nil {
            // Assembly pivots are the centers of their oriented footprints.
            let u = original.direction
            let v = Point2(-u.y, u.x)
            let corners = indices.flatMap { features[$0].footprint() }.map { Point2(dot($0, u), dot($0, v)) }
            let lo = corners.reduce(corners[0], simd_min)
            let hi = corners.reduce(corners[0], simd_max)
            center = u * ((lo.x + hi.x) * 0.5) + v * ((lo.y + hi.y) * 0.5)
        } else {
            center = original.xy
        }
        for i in indices {
            let r = features[i].xy - center
            let p = (target ?? center) + (turn == 90 ? Point2(-r.y, r.x) : r)
            features[i].origin.x = p.x
            features[i].origin.y = p.y
            features[i].rotation = (features[i].rotation + turn).truncatingRemainder(dividingBy: 360)
        }
        return original
    }
}
