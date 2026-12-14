import Foundation

extension PCPoint {
    init(_ p: Point2) { self.init(x: p.x, y: p.y) }
    var value: Point2 { Point2(x, y) }
}
extension PCVector {
    init(_ p: Point3) { self.init(x: p.x, y: p.y, z: p.z) }
    var value: Point3 { Point3(x, y, z) }
}

enum PickFilter: UInt32, CaseIterable, Identifiable, Sendable {
    case body, face, edge, vertex
    var id: UInt32 { rawValue }
    var title: String {
        switch self {
        case .body: "Body"
        case .face: "Face"
        case .edge: "Edge"
        case .vertex: "Vertex"
        }
    }
    var icon: String {
        switch self {
        case .body: "cube"
        case .face: "square.fill"
        case .edge: "line.diagonal"
        case .vertex: "circle.fill"
        }
    }
}

struct Selection: Equatable, Sendable {
    var id: PartID
    var filter: PickFilter = .body
    var element: Int = 0
}

/// Owns a Rust atomic flag. The evaluation and its cancellation handler each
/// hold a strong reference until they finish. Only pc_cancel_request mutates it.
final class CancelToken: @unchecked Sendable {
    let handle = pc_cancel_create()!
    func cancel() { pc_cancel_request(handle) }
    deinit { pc_cancel_free(handle) }
}

/// One immutable transaction. Raw PCBody views must never outlive their
/// KernelScene. GPU uploads copy into managed shared storage synchronously.
final class KernelScene: @unchecked Sendable {
    let handle: OpaquePointer
    let view: PCView
    let elapsed: Duration
    private let indices: [PartID: Int]

    private init(_ handle: OpaquePointer, elapsed: Duration) {
        self.handle = handle
        view = pc_view(handle)
        self.elapsed = elapsed
        let bodies = UnsafeBufferPointer(start: view.bodies, count: Int(view.count))
        indices = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($0.element.id, $0.offset) })
    }
    deinit { pc_scene_free(handle) }

    var bodies: UnsafeBufferPointer<PCBody> { .init(start: view.bodies, count: Int(view.count)) }
    func body(_ id: PartID) -> PCBody? { indices[id].map { bodies[$0] } }

    func solved(_ id: PartID) -> [Point2] {
        guard let b = body(id) else { return [] }
        return UnsafeBufferPointer(start: b.solved, count: Int(b.solvedCount)).map(\.value)
    }

    static func evaluate(
        _ project: Project, prior: KernelScene? = nil, token: CancelToken = CancelToken(),
        workers: Int = 4
    ) throws -> KernelScene {
        let start = ContinuousClock.now
        try project.validate()
        try check(
            pc_abi_version() == 1 && MemoryLayout<PCVertex>.stride == 28 && MemoryLayout<PCGuide>.stride == 16,
            "ProCore interface version mismatch.")
        var features = [PCFeature]()
        var points = [PCPoint]()
        var rules = [PCRule]()
        features.reserveCapacity(project.features.count)
        for f in project.features {
            var raw = PCFeature()
            raw.id = f.id
            raw.left = f.left
            raw.right = f.right
            raw.kind = f.operation.rawValue
            raw.origin = PCVector(f.origin)
            raw.size = PCVector(f.size)
            raw.angle = f.radians
            raw.parameter = f.parameter
            raw.scale = f.scale
            raw.shift = PCPoint(f.shift)
            raw.pointStart = UInt32(points.count)
            raw.pointCount = UInt32(f.profile.count)
            raw.ruleStart = UInt32(rules.count)
            raw.ruleCount = UInt32(f.constraints.count)
            points.append(contentsOf: f.profile.map(PCPoint.init))
            if let grid = f.grade {
                raw.pointCount = UInt32(grid.elevations.count)
                raw.shift = PCPoint(x: Double(grid.columns), y: Double(grid.rows))
                raw.parameter = grid.proposed ? 1 : 0
                points.append(contentsOf: grid.elevations.map(PCPoint.init))
            }
            if let component = f.component, f.operation == .wall {
                raw.pointCount = UInt32(component.openings.count * 2)
                for o in component.openings {
                    points.append(PCPoint(x: o.start, y: o.sill))
                    points.append(PCPoint(x: o.width, y: o.height))
                }
            }
            for r in f.constraints {
                rules.append(
                    PCRule(
                        kind: r.kind.rawValue, a: UInt32(r.a), b: UInt32(r.b), c: UInt32(r.c), d: UInt32(r.d),
                        value: r.value))
            }
            features.append(raw)
        }
        var error = PCError()
        let handle = withExtendedLifetime((prior, token)) {
            features.withUnsafeBufferPointer { fs in
                points.withUnsafeBufferPointer { ps in
                    rules.withUnsafeBufferPointer { rs in
                        var request = PCRequest(
                            features: fs.baseAddress, points: ps.baseAddress, rules: rs.baseAddress,
                            featureCount: UInt32(fs.count), pointCount: UInt32(ps.count), ruleCount: UInt32(rs.count),
                            workers: UInt32(max(1, min(4, workers))))
                        return pc_evaluate(&request, prior?.handle, token.handle, &error)
                    }
                }
            }
        }
        guard let handle else {
            let message = withUnsafeBytes(of: error.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let f = project.features.indices.contains(Int(error.node)) ? project.features[Int(error.node)] : nil
            throw CADFailure(f.map { "\($0.name) — \(message)" } ?? message, feature: f?.id)
        }
        return KernelScene(handle, elapsed: start.duration(to: .now))
    }

    func pick(project: Project, origin: Point3, direction: Point3, radius: Double, maxZ: Double, filter: PickFilter)
        -> Selection?
    {
        hitTest(project: project, origin: origin, direction: direction, radius: radius, maxZ: maxZ, filter: filter)?
            .selection
    }
    func hitTest(project: Project, origin: Point3, direction: Point3, radius: Double, maxZ: Double, filter: PickFilter)
        -> (selection: Selection, point: Point3)?
    {
        let mask = project.features.map { UInt8($0.visible ? 1 : 0) }
        let ray = PCRay(
            origin: PCVector(origin), direction: PCVector(direction), radius: radius, maxZ: maxZ,
            filter: filter.rawValue)
        var hit = PCHit()
        let found = mask.withUnsafeBufferPointer { pc_pick(handle, ray, $0.baseAddress, UInt32($0.count), &hit) }
        guard found, bodies.indices.contains(Int(hit.body)) else { return nil }
        return (Selection(id: bodies[Int(hit.body)].id, filter: filter, element: Int(hit.element)), hit.position.value)
    }
}

actor Regeneration {
    func build(_ project: Project, previous: KernelScene?, token: CancelToken) throws -> KernelScene {
        try Task.checkCancellation()
        return try KernelScene.evaluate(
            project, prior: previous, token: token,
            workers: ProcessInfo.processInfo.thermalState.rawValue >= 2 ? 2 : 4)
    }
}
