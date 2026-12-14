import Foundation
import simd

/// Traverse uses millimeters and the current level's elevation. The visitor
/// is swept across the floor with a conservative square clearance in each
/// obstacle's local frame. It is independent of the render triangle density.
struct WalkPose: Equatable, Sendable {
    var position: Point2
    var yaw: Double
    var pitch: Double = -0.11
    var eyeHeight: Double = 1580
    var fieldOfView: Double = 63

    var forward: Point2 { Point2(cos(yaw), sin(yaw)) }
    var right: Point2 { Point2(sin(yaw), -cos(yaw)) }
    func eye(on level: Level) -> Point3 {
        Point3(position.x, position.y, level.elevation + eyeHeight)
    }
    mutating func look(horizontal: Double, vertical: Double) {
        yaw = (yaw + horizontal).remainder(dividingBy: 2 * .pi)
        pitch = min(1.30, max(-1.30, pitch + vertical))
    }
    mutating func walk(_ input: Point2, seconds: Double, speed: Double, in plan: WalkPlan, collision: Bool) {
        let d = forward * input.y + right * input.x
        let length = simd_length(d)
        guard length > 0 && seconds > 0 && speed > 0 else { return }
        let delta = d / max(1, length) * (min(0.1, seconds) * min(5000, speed))
        position = plan.move(from: position, by: delta, collision: collision)
    }
}

struct ViewStation: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    let level: PartID
    let position: Point2
    let yaw: Double
    let pitch: Double
    let eye: Double
    let fov: Double
    init(name: String, level: PartID, pose: WalkPose) {
        self.id = UUID()
        self.name = name
        self.level = level
        position = pose.position
        yaw = pose.yaw
        pitch = pose.pitch
        eye = pose.eyeHeight
        fov = pose.fieldOfView
    }
    var pose: WalkPose { WalkPose(position: position, yaw: yaw, pitch: pitch, eyeHeight: eye, fieldOfView: fov) }
    func validate() throws {
        try check(
            (1...80).contains(name.count) && abs(position.x) <= 1e9 && abs(position.y) <= 1e9 && abs(yaw) <= 2 * .pi
                && abs(pitch) <= 1.3 && (950...2100).contains(eye) && (38...90).contains(fov),
            "Invalid saved walkthrough position.")
    }
}

struct WalkObstacle: Sendable {
    let center: Point2
    let axis: Point2
    let half: Point2
    let isWall: Bool
    let id: PartID
    var perpendicular: Point2 { Point2(-axis.y, axis.x) }
    func local(_ d: Point2) -> Point2 { Point2(simd_dot(d, axis), simd_dot(d, perpendicular)) }
    func clearance(_ p: Point2) -> Double {
        let a = simd_abs(local(p - center)) - half
        return max(a.x, a.y)
    }
    /// Time of entry on the finite segment. Sweeping avoids tunneling, even
    /// on a delayed frame or a wall thinner than one frame of movement.
    func entry(_ origin: Point2, _ delta: Point2, padding: Double) -> (time: Double, normal: Point2)? {
        let p = local(origin - center)
        let v = local(delta)
        let h = half + Point2(repeating: padding)
        var t = -Double.infinity
        var exit = Double.infinity
        var normal = Point2.zero
        for i in 0..<2 {
            if abs(v[i]) < 1e-10 {
                if abs(p[i]) >= h[i] { return nil }
            } else {
                let a = (-h[i] - p[i]) / v[i]
                let b = (h[i] - p[i]) / v[i]
                if min(a, b) > t {
                    t = min(a, b)
                    normal = (i == 0 ? axis : perpendicular) * (v[i] > 0 ? -1 : 1)
                }
                exit = min(exit, max(a, b))
            }
        }
        if exit < t || exit < 0 || t < -1e-8 || t > 1 { return nil }
        return (max(0, t), normal)
    }
    var corners: [Point2] {
        let u = axis * half.x
        let v = perpendicular * half.y
        return [center - u - v, center + u - v, center + u + v, center - u + v]
    }
}

struct WalkPlan: Sendable {
    static let radius = 175.0
    let level: Level
    let lo: Point2
    let hi: Point2
    let ceiling: Double?
    let obstacles: [WalkObstacle]
    let hasFloor: Bool
    let isCabinetRoom: Bool
    let terrain: [Feature]
    private let onlyTerrain: Bool
    func eyeLevel(at p: Point2) -> Level {
        var value = level
        if let height = terrain.compactMap({ $0.elevation(at: p) }).max() { value.elevation = height }
        return value
    }
    var center: Point2 { (lo + hi) * 0.5 }
    var span: Point2 { hi - lo }

    static func levels(in project: Project) -> [Level] {
        let ids = Set(
            project.features.compactMap { f -> PartID? in
                guard f.visible, let c = f.component, c.category.walkSurface || c.category == .wall else { return nil }
                return c.level
            })
        return (project.building?.levels ?? []).filter { ids.contains($0.id) }
    }
    init(project: Project, scene: KernelScene, level: Level, eyeHeight: Double = 1580) throws {
        self.level = level
        let grounds = project.features.filter { $0.visible && $0.grade != nil && $0.levelID == level.id }
        terrain = grounds
        onlyTerrain =
            !grounds.isEmpty
            && !project.features.contains {
                $0.visible && $0.levelID == level.id && $0.grade == nil && $0.component?.category.walkSurface == true
            }
        let z = level.elevation
        let head = z + max(1780, eyeHeight + 130)
        var boxes = [WalkObstacle]()
        var low = Point2(repeating: Double.infinity)
        var high = -low
        var wallTops = [Double]()
        var floor = false
        var hasCabinets = false
        var openAir = false
        for f in project.features where f.visible {
            guard let body = scene.body(f.id) else { throw CADFailure("The walkthrough model needs to be rebuilt.") }
            let c = f.component?.category
            let onLevel = f.component?.level == level.id
            let minZ = body.minPoint.z
            let maxZ = body.maxPoint.z
            if onLevel && (c == .wall || c?.walkSurface == true) {
                low = simd_min(low, Point2(body.minPoint.x, body.minPoint.y))
                high = simd_max(high, Point2(body.maxPoint.x, body.maxPoint.y))
                if c?.walkSurface == true { floor = true }
                if c?.landscape == true || c == .deck { openAir = true }
                if c == .wall && maxZ > z + 1800 { wallTops.append(maxZ) }
            }
            if onLevel && (c?.roof == true || c == .ceiling) { openAir = true }
            if onLevel && c == .cabinet { hasCabinets = true }
            if c == .terrain { continue }
            let grade = grounds.compactMap { $0.elevation(at: f.xy) }.max() ?? z
            let clearanceTop = head + grade - z
            guard maxZ > grade + 55 && minZ < clearanceTop else { continue }
            if c == .flooring || c == .slab || c == .footing || c == .baseboard || c == .crown || c == .hardware {
                continue
            }
            if f.operation == .wall, let wall = f.component {
                var cursor = 0.0
                func append(until end: Double) {
                    if end > cursor {
                        let midpoint = f.start + f.direction * ((cursor + end) / 2)
                        boxes.append(
                            WalkObstacle(
                                center: midpoint, axis: f.direction, half: Point2(end - cursor, f.size.y) / 2,
                                isWall: true, id: f.id))
                    }
                }
                for opening in wall.openings.sorted(by: { $0.start < $1.start }) {
                    guard opening.kind == .door, opening.sill + minZ <= grade + 55,
                        minZ + opening.sill + opening.height >= clearanceTop
                    else { continue }
                    append(until: opening.start)
                    cursor = opening.start + opening.width
                }
                append(until: f.size.x)
            } else if c == .tree && minZ + f.size.z * 0.38 > clearanceTop {
                boxes.append(
                    WalkObstacle(
                        center: f.xy, axis: Point2(1, 0), half: Point2(repeating: 0.0335 * f.size.x), isWall: false,
                        id: f.id))
            } else if f.operation.isBlockFamily {
                boxes.append(
                    WalkObstacle(
                        center: f.xy, axis: f.direction, half: Point2(f.size.x, f.size.y) * (f.scale * 0.5),
                        isWall: false, id: f.id))
            } else {
                let d = body.maxPoint.value - body.minPoint.value
                boxes.append(
                    WalkObstacle(
                        center: Point2(body.origin.x, body.origin.y), axis: Point2(1, 0), half: Point2(d.x, d.y) / 2,
                        isWall: false, id: f.id))
            }
        }
        try check(
            low.x.isFinite && high.x - low.x > 2 * Self.radius && high.y - low.y > 2 * Self.radius,
            "A walkthrough needs a building level with visible, correctly scaled walls or floors. Check your plan scale."
        )
        lo = low
        hi = high
        obstacles = boxes
        hasFloor = floor
        isCabinetRoom = hasCabinets
        ceiling = openAir || wallTops.isEmpty ? nil : wallTops.sorted()[wallTops.count / 2]
    }
    func inside(_ p: Point2) -> Bool {
        p.x >= lo.x && p.y >= lo.y && p.x <= hi.x && p.y <= hi.y
            && (!onlyTerrain || terrain.contains { $0.elevation(at: p) != nil })
    }
    func allows(_ p: Point2) -> Bool {
        inside(p) && !obstacles.contains { $0.clearance(p) < Self.radius }
    }
    func move(from p: Point2, by d: Point2, collision: Bool = true) -> Point2 {
        guard inside(p), d.x.isFinite, d.y.isFinite else { return p }
        let clipped = simd_min(hi, simd_max(lo, p + d))
        guard collision else { return clipped }
        var q = p
        var remaining = clipped - p
        // Continue tangentially after a hit. Stop at a second opposing wall.
        for _ in 0..<4 {
            let length = simd_length(remaining)
            if length < 1e-6 { break }
            var earliest = 1.0
            var normal = Point2.zero
            for box in obstacles {
                if let hit = box.entry(q, remaining, padding: Self.radius), hit.time <= earliest {
                    earliest = hit.time
                    normal = hit.normal
                }
            }
            if normal == .zero {
                q += remaining
                break
            }
            q += remaining * max(0, earliest - 0.05 / length)
            remaining *= 1 - earliest
            remaining -= normal * simd_dot(remaining, normal)
            remaining = simd_min(hi, simd_max(lo, q + remaining)) - q
        }
        return allows(q) ? q : p
    }
    func start() throws -> WalkPose {
        // Prefer an unobstructed view into the space, never the center of an
        // island or partition. Use a bounded set of candidates on large plans.
        let focus = center + Point2(0, span.y * 0.15)
        var best: (Double, Point2)?
        var samples = [(Point2, Double)]()
        let nx = obstacles.count > 1000 ? 11 : 21
        for j in 0..<nx {
            for i in 0..<nx {
                let uv = (Point2(Double(i), Double(j)) + 0.5) / Double(nx)
                let p = lo + uv * span
                let edge = min(p.x - lo.x, hi.x - p.x, p.y - lo.y, hi.y - p.y)
                if edge < Self.radius || !inside(p) { continue }
                var clearance = edge
                for box in obstacles {
                    clearance = min(clearance, box.clearance(p))
                    if clearance < Self.radius { break }
                }
                if clearance < Self.radius { continue }
                if !isCabinetRoom { samples.append((p, clearance)) }
                let ideal = isCabinetRoom ? Point2(0.74, 0.085) : Point2(0.50, 0.25)
                let weight = isCabinetRoom ? 0.07 : 0.40
                let score = simd_distance(uv, ideal) - weight * min(1, clearance / 1200)
                if best == nil || score < best!.0 { best = (score, p) }
            }
        }
        guard var position = best?.1 else {
            throw CADFailure(
                "No clear starting point was found. Check scale and wall spacing or hide obstructing bodies.")
        }
        var heading = atan2(focus.y - position.y, focus.x - position.x)
        if !isCabinetRoom {
            var bestScore = -Double.infinity
            // Use one circular depth profile per candidate. Score the whole
            // horizontal field rather than aiming down one long narrow gap.
            let diagonal = simd_length(span)
            let rays = (0..<36).map { i in
                let a = Double(i) * Double.pi / 18
                return Point2(cos(a), sin(a)) * diagonal
            }
            let count = min(samples.count, min(42, max(1, 2300 / max(1, obstacles.count))))
            var positions = [(position, 1200.0)]
            for i in 0..<count {
                positions.append(samples[(i * samples.count + samples.count / 2) / count])
            }
            for (p, clearance) in positions {
                let profile = rays.map { ray -> Double in
                    var distance = 1.0
                    for i in 0..<2 where abs(ray[i]) > 1e-9 {
                        let edge = ray[i] > 0 ? hi[i] : lo[i]
                        distance = min(distance, (edge - p[i]) / ray[i])
                    }
                    for box in obstacles {
                        if let entry = box.entry(p, ray, padding: 0) { distance = min(distance, entry.time) }
                    }
                    return distance
                }
                for j in 0..<rays.count {
                    var sum = 0.0
                    var minDepth = 1.0
                    for k in -4...4 {
                        let depth = profile[(j + k + 36) % 36]
                        sum += depth
                        minDepth = min(minDepth, depth)
                    }
                    let facing = dot(center - p, rays[j]) / (diagonal * diagonal)
                    let score =
                        sum / 9 + profile[j] * 0.15 + minDepth * 0.72 + 0.06 * facing + 0.04 * min(1, clearance / 750)
                    if score > bestScore {
                        bestScore = score
                        position = p
                        heading = Double(j) * Double.pi / 18
                    }
                }
            }
        }
        return WalkPose(
            position: position, yaw: heading, pitch: isCabinetRoom ? -0.10 : -0.12, fieldOfView: isCabinetRoom ? 58 : 63
        )
    }
}
