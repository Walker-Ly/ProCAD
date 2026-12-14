import Foundation
import simd

/// Ridge sets a roof from the extents of one rectangular wall group.
/// The overhang is horizontal and measured to the exterior face.
struct RoofSet: Sendable {
    var level: Level
    var center = Point2.zero
    var length = 9000.0
    var span = 6400.0
    var eaves = 2800.0
    var overhang = 380.0
    var pitch = 5.0
    var thickness = 155.0
    var yaw = 0.0
    var material: Finish = .seam
    var infill: Finish = .whiteLap
    var gables = true
    var wallDepth = 150.0

    init(level: Level) { self.level = level }

    mutating func fit(_ project: Project) throws {
        let walls = project.features.filter {
            $0.visible && $0.component?.category == .wall && $0.component?.level == level.id
        }
        guard let longest = walls.max(by: { $0.size.x < $1.size.x }) else {
            throw CADFailure("This level has no visible walls to fit.")
        }
        yaw = longest.rotation
        let u = longest.direction
        let v = Point2(-u.y, u.x)
        var lo = Point2(repeating: Double.infinity)
        var hi = -lo
        for f in walls {
            for p in f.footprint() {
                let local = Point2(simd_dot(p, u), simd_dot(p, v))
                lo = simd_min(local, lo)
                hi = simd_max(local, hi)
            }
        }
        let mid = (lo + hi) * 0.5
        center = u * mid.x + v * mid.y
        length = hi.x - lo.x
        span = hi.y - lo.y
        eaves = (walls.map { $0.origin.z + $0.size.z }.max() ?? 2800) - level.elevation
        wallDepth = longest.size.y
    }
    var rise: Double { (span * 0.5 + overhang) * pitch / 12 }
    var area: Double { (length + 2 * overhang) * hypot(span + 2 * overhang, 2 * rise) }
    func parts() throws -> [Feature] {
        try check(
            (1...1e8).contains(span) && (1...1e8).contains(length) && (0...1e7).contains(overhang)
                && (0.01...120).contains(pitch) && thickness > 0
                && (!gables || (wallDepth > 0 && length > 2 * wallDepth)),
            "Check the span, overhang, pitch, panel thickness and gable depth.")
        var roof = Feature.part(.gableRoof, level: level)
        roof.size = Point3(length + 2 * overhang, span + 2 * overhang, rise)
        roof.origin = Point3(center.x, center.y, level.elevation + eaves - overhang * pitch / 12)
        roof.parameter = thickness
        roof.rotation = yaw
        roof.finish = material
        guard gables else { return [roof] }
        var items = [roof]
        for side: Double in [-1, 1] {
            var end = Feature.part(.gableEnd, level: level)
            let p = center + roof.direction * (side * (length - wallDepth) * 0.5)
            end.origin = Point3(p.x, p.y, level.elevation + eaves)
            end.size = Point3(wallDepth, span, span * pitch / 24)
            end.rotation = yaw
            end.finish = infill
            items.append(end)
        }
        return items
    }
}

/// Grove places real planting components at equal arclengths. Maximum
/// spacing is an upper bound, with a plant at each end of an open row.
struct PlantingRow: Sendable {
    var level: Level
    var start = Point2(-4000, 0), end = Point2(4000, 0)
    var type = Category.shrub
    var spacing = 940.0
    var spread = 840.0
    var height = 720.0
    var finish = Finish.boxwood
    func places() throws -> [Feature] {
        let length = simd_distance(start, end)
        try check(
            type.plant && length.isFinite && length > 0.1 && spacing >= 1 && length / spacing <= 499 && spread > 0
                && height > 0,
            "Set a positive spread, height and spacing. Choose a distinct end point and up to 500 plants per row.")
        let n = max(1, Int(ceil(length / spacing)))
        return (0...n).map { i in
            var f = Feature.part(type, level: level)
            let p = start + (end - start) * (Double(i) / Double(n))
            f.name = finish.name + " " + String(i + 1)
            f.origin = Point3(p.x, p.y, level.elevation)
            f.finish = finish
            f.size = Point3(spread, spread, height)
            return f
        }
    }
}

extension Feature {
    /// Use the solved sketch wherever a plan, site layout or footprint is
    /// derived. The editable profile alone can still be unconstrained.
    func planOutline(_ scene: KernelScene? = nil) -> [Point2] {
        if operation == .extrude {
            let solved = scene?.solved(id) ?? []
            let points = solved.isEmpty ? profile : solved
            let u = direction
            let v = Point2(-u.y, u.x)
            return points.map { xy + (u * $0.x + v * $0.y) * scale }
        }
        if component?.category.plant == true || operation == .cylinder {
            let r = size.x * scale * (operation == .cylinder ? 1 : 0.5)
            return (0..<48).map { i in
                let a = Double(i) * .pi / 24
                return xy + Point2(cos(a), sin(a)) * r
            }
        }
        return footprint()
    }
    static func zone(_ category: Category, level: Level, points: [Point2], depth: Double, finish: Finish) throws
        -> Feature
    {
        try check(
            category.planarFinish && (3...2048).contains(points.count) && depth > 0,
            "Draw a closed surface with at least three corners and a positive thickness.")
        let low = points.reduce(points[0], simd_min)
        let high = points.reduce(points[0], simd_max)
        let center = (high + low) * 0.5
        var f = Feature.part(category, level: level)
        f.operation = .extrude
        f.size = Point3(high.x - low.x, high.y - low.y, depth)
        let z = category.landscape || category == .deck ? level.elevation - depth : f.origin.z
        f.origin = Point3(center.x, center.y, z)
        f.profile = points.map { $0 - center }
        f.finish = finish
        return f
    }

    /// Place a cladding leaf with the cutouts on the selected side. Opening
    /// IDs are independent so the skin can be revised after placement.
    func skin(inside: Bool, thickness: Double, finish: Finish) throws -> Feature {
        guard let wall = component, wall.category == .wall, thickness > 0 else {
            throw CADFailure("Select a wall and set a positive cladding thickness.")
        }
        let p = xy + Point2(-direction.y, direction.x) * ((inside ? 1 : -1) * (size.y + thickness) * 0.5)
        let holes = wall.openings.map { o -> Aperture in
            var copy = o
            copy.id = UUID()
            return copy
        }
        return Feature(
            name: String(name.prefix(226)) + " · " + (inside ? "left" : "right") + " cladding", operation: .wall,
            size: Point3(size.x, thickness, size.z), origin: Point3(p.x, p.y, origin.z), rotation: rotation,
            finish: finish,
            component: Component(category: .cladding, level: wall.level, openings: holes))
    }
}

/// One scheduled item per assembly. Auxiliary rails, legs and upholstery
/// are distinct design solids. The scheduled base carries the unit cost.
struct FixtureKit: Sendable {
    enum Kind: String, CaseIterable, Sendable, Identifiable {
        case sofa = "Sofa"
        case dining = "Dining table"
        case chair = "Chair"
        case bed = "Bed"
        case bench = "Garden bench"
        case pergola = "Pergola"
        var id: String { rawValue }
        var defaults: Point3 {
            switch self {
            case .sofa: Point3(2150, 880, 855)
            case .dining: Point3(1960, 910, 750)
            case .chair: Point3(490, 520, 850)
            case .bed: Point3(1680, 2120, 1050)
            case .bench: Point3(1680, 520, 750)
            case .pergola: Point3(4500, 3000, 2600)
            }
        }
    }
    var level: Level
    var kind: Kind
    var origin = Point2.zero
    var size: Point3
    var yaw = 0.0
    var finish: Finish
    init(level: Level, kind: Kind) {
        self.level = level
        self.kind = kind
        size = kind.defaults
        finish = [.bed, .sofa, .chair].contains(kind) ? .linenFabric : .teak
    }
    func parts() throws -> [Feature] {
        try check(size.min() >= 200 && size.max() <= 1e6, "Choose dimensions of at least 200 mm.")
        let w = size.x
        let d = size.y
        let h = size.z
        let facing = yaw * .pi / 180
        let a = Point2(cos(facing), sin(facing))
        let b = Point2(-a.y, a.x)
        var result: [Feature] = []
        func part(
            _ name: String, _ x: Double, _ y: Double, _ z: Double, _ width: Double, _ depth: Double, _ tall: Double,
            _ material: Finish, round: Double = 0, role: Category? = nil
        ) {
            let p = origin + a * x + b * y
            let type = role ?? (result.isEmpty ? .furniture : nil)
            let curved = round > 0 && type == nil
            var f = Feature(
                name: name, operation: curved ? .fillet : .block, size: Point3(width, depth, tall),
                origin: Point3(p.x, p.y, level.elevation + z), rotation: yaw,
                parameter: curved ? min(round, min(width, depth) * 0.42) : 0,
                finish: material, component: type.map { Component(category: $0, level: level.id) })
            if type == nil && material == finish { f.upholstery = true }
            result.append(f)
        }
        func feet(_ top: Double, _ thickness: Double, _ inset: Double, _ material: Finish, role: Category? = nil) {
            for i: Double in [-1, 1] {
                for j: Double in [-1, 1] {
                    part(
                        "Leg", i * (w * 0.5 - inset), j * (d * 0.5 - inset), 0, thickness, thickness, top, material,
                        role: role)
                }
            }
        }
        switch kind {
        case .dining:
            part("Dining top", 0, 0, h * 0.936, w, d, h * 0.064, finish)
            feet(h * 0.936, min(w, d) * 0.08, min(w, d) * 0.14, .walnut)
        case .chair, .bench:
            let board = kind == .bench ? Finish.teak : .walnut
            part(kind.rawValue + " seat", 0, 0, h * 0.46, w, d, h * 0.085, finish)
            feet(h * 0.46, min(w, d) * 0.075, min(w, d) * 0.13, board)
            for i: Double in [-1, 1] {
                part("Back rail", i * w * 0.43, d * 0.445, h * 0.545, w * 0.055, d * 0.075, h * 0.455, board)
            }
            part("Backrest", 0, d * 0.38, h * 0.69, w, d * 0.055, h * 0.265, finish, round: 12)
        case .sofa:
            part("Upholstered frame", 0, 0, h * 0.11, w, d, h * 0.235, finish)
            feet(h * 0.11, min(w, d) * 0.065, min(w, d) * 0.12, .walnut)
            for i: Double in [-1, 1] {
                part("Armrest", i * w * 0.46, 0, h * 0.345, w * 0.08, d, h * 0.395, finish, round: 44)
            }
            for i in -1...1 {
                part(
                    "Seat cushion", Double(i) * w * 0.28, -d * 0.103, h * 0.345, w * 0.276, d * 0.794, h * 0.191,
                    finish, round: 36)
                part(
                    "Back cushion", Double(i) * w * 0.28, d * 0.395, h * 0.345, w * 0.277, d * 0.21, h * 0.655, finish,
                    round: 55)
            }
        case .bed:
            part("Bed frame", 0, 0, 0, w, d, h * 0.26, finish)
            part("Headboard", 0, d * 0.473, h * 0.26, w, d * 0.054, h * 0.74, finish, round: 19)
            part("Mattress", 0, -d * 0.032, h * 0.26, w * 0.996, d * 0.936, h * 0.249, .pearl, round: 52)
            part("Coverlet", 0, -d * 0.188, h * 0.509, w, d * 0.624, h * 0.067, finish, round: 32)
            for i: Double in [-1, 1] {
                part("Pillow", i * w * 0.235, d * 0.281, h * 0.509, w * 0.412, d * 0.25, h * 0.112, .cream, round: 67)
            }
        case .pergola:
            try check(
                w >= 1450 && d >= 1450 && h >= 1200,
                "The pergola needs a span and depth of at least 1,450 mm and height of at least 1,200 mm.")
            let z = h - 270
            feet(z, 128, 210, finish, role: .column)
            for s: Double in [-1, 1] { part("Carrier", 0, s * (d / 2 - 210), z, w, 128, 172, finish, role: .beam) }
            let n = min(125, Int((w - 180) / 355) + 1)
            for i in 0..<n {
                part(
                    "Shade batten", (w - 180) * (Double(i) / Double(n - 1) - 0.5), 0, h - 98, 67, d, 98, finish,
                    role: .joist)
            }
        }
        return result
    }
}

extension Project {
    mutating func addAssembly(_ name: String, _ members: [Feature], level: Level) throws {
        try check(
            !members.isEmpty && features.count + members.count <= 8192, "Assembly is empty or over the model limit.")
        if building == nil { building = Building(levels: [level]) }
        let group = Assembly(name: name)
        groups.append(group)
        for var f in members {
            f.group = group.id
            if f.component == nil { f.detailLevel = level.id }
            features.append(f)
        }
    }

    func finishTargets(_ indices: [Int]) -> [Int] {
        let groups = Set(
            indices.compactMap { i in features[i].component?.category == .furniture ? features[i].group : nil })
        guard !groups.isEmpty else { return indices }
        let ids = Set(indices)
        return indices
            + features.indices.filter { i in
                let f = features[i]
                return !ids.contains(i) && f.upholstery == true && f.group.map(groups.contains) == true
            }
    }
}

/// Vista fills a wall's rough openings. Each pane or leaf remains an
/// independent, priced solid. The opening schedule remains wall-based.
struct InfillKit: Sendable {
    var windows = true
    var doors = true
    var pane = Finish.glass
    var leaf = Finish.oak
    var frame = 38.0
    var openAngle = 90.0
    var hingeAtStart = true
    var paneThickness = 10.0
    func parts(for wall: Feature) throws -> [Feature] {
        guard let role = wall.component, role.category == .wall else {
            throw CADFailure("Choose a wall with openings.")
        }
        try check(
            frame >= 0 && frame <= 300 && paneThickness > 0 && paneThickness < wall.size.y && abs(openAngle) <= 180,
            "Check the reveal, glazing thickness and opening angle.")
        var pieces = [Feature]()
        let u = wall.direction
        for (i, o) in role.openings.enumerated() {
            let width = o.width - 2 * frame
            let name = String(wall.name.prefix(170)) + " · " + o.kind.rawValue + " " + String(i + 1)
            if o.kind == .window && windows {
                let h = o.height - 2 * frame
                try check(min(width, h) > 0, "The chosen reveal leaves no clear glazing area.")
                let p = wall.start + u * (o.start + 0.5 * o.width)
                let f = Feature(
                    name: name, operation: .block, size: Point3(width, paneThickness, h),
                    origin: Point3(p.x, p.y, wall.origin.z + o.sill + frame), rotation: wall.rotation, finish: pane,
                    component: Component(category: .glazing, level: role.level))
                pieces.append(f)
            }
            if o.kind == .door && doors {
                let depth = min(44, wall.size.y * 0.7)
                let h = o.height - frame - 12
                let w = width - depth
                try check(min(w, h) > 0, "The door leaf does not fit this opening.")
                let sign: Double = hingeAtStart ? 1 : -1
                let hinge = wall.start + u * (o.start + 0.5 * o.width - sign * 0.5 * w)
                let theta = wall.radians + sign * openAngle * .pi / 180
                let p = hinge + Point2(cos(theta), sin(theta)) * (0.5 * w * sign)
                let f = Feature(
                    name: name, operation: .block, size: Point3(w, depth, h),
                    origin: Point3(p.x, p.y, wall.origin.z + 12), rotation: theta * 180 / .pi, finish: leaf,
                    component: Component(category: .doorLeaf, level: role.level))
                pieces.append(f)
            }
        }
        try check(!pieces.isEmpty, "This wall has no openings of the selected kind.")
        return pieces
    }
}
