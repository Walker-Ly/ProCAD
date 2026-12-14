import Foundation
import simd

/// Wall coordinates are measured from the first point of the wall centerline.
/// Preserve the part ID and material when the wall or opening is edited.
struct OpeningMount: Codable, Equatable, Sendable {
    let wallID: PartID
    let apertureID: UUID
    var hingeAtStart = true
    var angle = 90.0

    func fitted(to host: Feature) throws -> Feature {
        guard host.id == wallID, host.component?.category == .wall,
            let opening = host.component?.openings.first(where: { $0.id == apertureID })
        else {
            throw CADFailure("This door or window has lost its wall opening.")
        }
        var one = host
        one.component?.openings = [opening]
        let kit = InfillKit(
            frame: 0, openAngle: angle, hingeAtStart: hingeAtStart,
            paneThickness: min(12, host.size.y * 0.3))
        var part = try kit.parts(for: one)[0]
        part.mount = self
        part.name = opening.kind == .door ? "Door leaf" : "Window pane"
        return part
    }
}

extension Project {
    static func blueprint() -> Project {
        let building = Building()
        var book = DrawingBook()
        book.liveBlueprint = true
        book.style = .blueprint
        var floor = DrawingPage(kind: .floor, level: building.levels[0])
        floor.hidden.removeAll { $0 == .hardscape || $0 == .plants }
        book.save(floor)
        return Project(name: "Untitled blueprint", building: building, drawings: book)
    }

    func validatedMounts() throws {
        guard features.contains(where: { $0.mount != nil }) else { return }
        let walls = Dictionary(
            uniqueKeysWithValues: features.filter { $0.component?.category == .wall }.map { ($0.id, $0) })
        var occupied = [PartID: Set<UUID>]()
        for f in features {
            guard let mount = f.mount else { continue }
            guard let host = walls[mount.wallID], occupied[host.id, default: []].insert(mount.apertureID).inserted
            else {
                throw CADFailure("Missing wall or duplicate fitted opening.")
            }
            let expected = try mount.fitted(to: host)
            try check(
                f.component == expected.component && f.operation == expected.operation && f.scale == 1
                    && simd_distance(f.origin, expected.origin) < 1e-6 && simd_distance(f.size, expected.size) < 1e-6
                    && abs(f.rotation - expected.rotation) < 1e-8,
                "Edit the host wall or its opening to change a fitted door or window.")
        }
    }

    func updatingMounts(from old: Project) throws -> Project {
        guard features.contains(where: { $0.mount != nil }) else { return self }
        var result = self
        var walls = [PartID: Feature]()
        for f in features where f.component?.category == .wall { walls[f.id] = f }
        let prior = Dictionary(uniqueKeysWithValues: old.features.map { ($0.id, $0) })
        result.features = try features.compactMap { f in
            guard let mount = f.mount, let original = prior[f.id], let known = original.mount else { return f }
            guard let host = walls[mount.wallID],
                host.component?.openings.contains(where: { $0.id == mount.apertureID }) == true
            else {
                return nil
            }
            if prior[host.id] == host && mount == known { return f }
            let fit = try mount.fitted(to: host)
            var replacement = f
            replacement.origin = fit.origin
            replacement.size = fit.size
            replacement.rotation = fit.rotation
            replacement.component = fit.component
            return replacement
        }
        return result
    }

    func closestWall(at target: Point2, level: PartID, tolerance: Double) -> Feature? {
        var best = Double.infinity
        var wall: Feature?
        for f in features where f.visible && f.levelID == level && f.component?.category == .wall {
            let u = f.direction
            let distance = simd_distance(target, f.start + u * max(0, min(f.size.x, dot(target - f.start, u))))
            if distance < best && distance <= tolerance + f.size.y / 2 {
                best = distance
                wall = f
            }
        }
        return wall
    }

    mutating func placeOpening(
        _ kind: Aperture.Kind, inWall id: PartID, at point: Point2, width: Double,
        height: Double, sill: Double, hinge: Bool, angle: Double
    ) throws -> Feature {
        guard let i = features.firstIndex(where: { $0.id == id && $0.component?.category == .wall }) else {
            throw CADFailure("Click an existing wall to place the opening.")
        }
        var wall = features[i]
        let start = dot(point - wall.start, wall.direction) - width / 2
        let o = Aperture(kind: kind, start: start, width: width, height: height, sill: kind == .door ? 0 : sill)
        try check(
            o.width > 0 && o.height > 0 && o.sill >= 0 && o.start > 0 && o.start + o.width < wall.size.x
                && o.sill + o.height < wall.size.z,
            "Keep the opening inside the wall ends and below its top.")
        try check(
            wall.component!.openings.count < 64
                && !wall.component!.openings.contains {
                    o.start <= $0.start + $0.width && $0.start <= o.start + o.width && o.sill <= $0.sill + $0.height
                        && $0.sill <= o.sill + o.height
                }, "Leave clear wall between openings. Each wall supports up to 64.")
        wall.component?.openings.append(o)
        let mount = OpeningMount(wallID: wall.id, apertureID: o.id, hingeAtStart: hinge, angle: angle)
        let part = try mount.fitted(to: wall)
        features[i] = wall
        put(part)
        return part
    }

    /// Opposite outside corners. End walls span the full width. The returns
    /// stop at the two inside faces, so material and floor areas do not overlap.
    mutating func placeRoom(
        from a: Point2, to b: Point2, level: Level, thickness: Double, height: Double,
        finish: Finish, floor: Bool
    ) throws -> Feature {
        let lo = simd_min(a, b)
        let hi = simd_max(a, b)
        let t = thickness
        try check(
            t > 0 && height > 0 && (hi - lo).min() > 2 * t, "Drag beyond two wall thicknesses in both directions.")
        var walls = [Feature]()
        for (p, q) in [
            (Point2(lo.x, lo.y + t / 2), Point2(hi.x, lo.y + t / 2)),
            (Point2(hi.x - t / 2, lo.y + t), Point2(hi.x - t / 2, hi.y - t)),
            (Point2(hi.x, hi.y - t / 2), Point2(lo.x, hi.y - t / 2)),
            (Point2(lo.x + t / 2, hi.y - t), Point2(lo.x + t / 2, lo.y + t)),
        ] {
            var f = Feature.part(.wall, level: level)
            f.anchor(p, q)
            f.size.y = t
            f.size.z = height
            f.finish = finish
            walls.append(f)
        }
        if floor {
            var f = Feature.part(.flooring, level: level)
            f.anchor(lo + Point2(repeating: t), hi - Point2(repeating: t))
            f.origin.z -= f.size.z
            walls.append(f)
        }
        for part in walls { put(part) }
        return walls[0]
    }
}
