import Foundation

/// Reuse verified takeoff coordinates for an explicit modeling operation.
/// Traces and their prices stay independent of the resulting solids.
enum TraceTarget: Hashable, Identifiable, Sendable {
    case part(Category)
    case downlight
    var id: String { title }
    var title: String {
        switch self {
        case .part(let c): c.rawValue
        case .downlight: "Recessed light"
        }
    }
    var finish: Finish {
        switch self {
        case .part(let c): c.finish
        case .downlight: .cream
        }
    }
}
extension TallyItem {
    var targets: [TraceTarget] {
        switch path.kind {
        case .region: return [Category.flooring, .deck, .paving, .lawn, .bed, .ceiling, .soffit].map(TraceTarget.part)
        case .run:
            return [Category.wall, .baseboard, .crown, .backsplash, .fence, .hedge, .retainingWall, .beam].map(
                TraceTarget.part)
        case .count:
            switch symbol {
            case .marker: return [.part(.column), .part(.tree), .part(.shrub), .downlight]
            case .planting: return [.part(.tree), .part(.shrub)]
            case .post: return [.part(.column)]
            case .light: return [.downlight]
            default: return []
            }
        }
    }
    func existingParts(in project: Project) -> [Feature] {
        guard let assembly else { return [] }
        return project.features.filter { $0.group == assembly }
    }
}

struct TraceBuild: Sendable {
    var target: TraceTarget
    var width: Double
    var height: Double
    var base: Double
    var followGrade = false
    var intensity = 3.2

    init(_ target: TraceTarget) {
        self.target = target
        switch target {
        case .downlight:
            width = 125
            height = 8
            base = 2692
        case .part(let category):
            let part = Feature.part(category, level: Level(name: "Datum", elevation: 0))
            width = part.size.y
            height = part.size.z
            base = part.origin.z
        }
    }

    func applying(_ item: TallyItem, on page: DrawingPage, level: Level, in project: Project) throws -> Project {
        try check(
            page.kind.plan && (page.levelID == nil || page.levelID == level.id),
            "Create plan components on the same level as their measurement.")
        if let building = project.building {
            try check(building.levels.contains(level), "The selected level has changed.")
        }
        try check(
            item.targets.contains(target) && item.existingParts(in: project).isEmpty,
            "Choose an available component for an unbuilt trace.")
        guard let stored = project.drawings?.pages.first(where: { $0.id == page.id }), stored == page,
            let index = stored.items.firstIndex(of: item)
        else { throw CADFailure("The measurement has changed. Select it again.") }
        try check(
            (0.01...1e8).contains(height) && (0.01...1e8).contains(width) && abs(base) <= 1e8,
            "Check the component dimensions and elevation.")
        if target == .downlight {
            let n = project.features.filter { $0.downlight != nil }.count
            try check(
                n + item.path.points.count <= 16 && (0.01...16).contains(intensity),
                "The model supports up to 16 light sources. Use a strength between 0.01 and 16.")
        }
        let stations = item.path.points
        var parts: [Feature] = []
        let z = level.elevation + base
        switch target {
        case .downlight:
            for p in stations {
                parts.append(
                    Feature(
                        name: "Recessed light", operation: .cylinder, size: Point3(width, width, height),
                        origin: Point3(p.x, p.y, z), finish: .cream, downlight: intensity, detailLevel: level.id))
            }
        case .part(let category):
            switch item.path.kind {
            case .region:
                var f = try Feature.zone(
                    category, level: level, points: stations, depth: height, finish: category.finish)
                f.origin.z = z
                parts = [f]
            case .run:
                for (a, b) in zip(stations, stations.dropFirst()) {
                    var f = Feature.part(category, level: level)
                    f.anchor(a, b)
                    f.origin.z = z
                    f.size.y = width
                    f.size.z = height
                    parts.append(f)
                }
            case .count:
                for p in stations {
                    var f = Feature.part(category, level: level)
                    let elevation: Double
                    if followGrade {
                        guard let ground = project.ground(at: p, on: level.id) else {
                            throw CADFailure("Every point needs a visible survey on this level when following grade.")
                        }
                        elevation = ground + base
                    } else {
                        elevation = z
                    }
                    f.origin = Point3(p.x, p.y, elevation)
                    f.size = Point3(width, width, height)
                    parts.append(f)
                }
            }
        }
        for i in parts.indices where parts.count > 1 { parts[i].name += " " + String(i + 1) }
        var next = project
        try next.addAssembly(String((page.number + " · " + item.name).prefix(96)), parts, level: level)
        var updated = page
        updated.tally?[index].assembly = next.groups.last?.id
        next.drawings?.save(updated)
        try next.validate()
        return next
    }
}
