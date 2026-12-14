import Foundation

typealias Point2 = SIMD2<Double>
typealias Point3 = SIMD3<Double>
typealias PartID = UInt64

struct CADFailure: LocalizedError, Sendable, Equatable {
    var detail: String
    var feature: PartID?
    init(_ message: String, feature: PartID? = nil) {
        self.detail = message
        self.feature = feature
    }
    var errorDescription: String? { detail }
}

func check(_ valid: Bool, _ message: String) throws {
    if !valid { throw CADFailure(message) }
}

enum Operation: UInt32, Codable, CaseIterable, Identifiable, Sendable {
    case block, cylinder, fillet, chamfer, shell, extrude, revolve, loft, sweep, union, cut, intersect, wall, girder,
        crown, gable, shed, gableEnd, tree, shrub, terrain
    var id: UInt32 { rawValue }
    var title: String {
        switch self {
        case .block: "Block"
        case .cylinder: "Cylinder"
        case .fillet: "Fillet"
        case .chamfer: "Chamfer"
        case .shell: "Shell"
        case .extrude: "Extrude"
        case .revolve: "Revolve"
        case .loft: "Loft"
        case .sweep: "Sweep"
        case .union: "Union"
        case .cut: "Subtract"
        case .intersect: "Intersect"
        case .wall: "Wall"
        case .girder: "I-beam"
        case .crown: "Crown"
        case .gable: "Gable roof"
        case .shed: "Shed roof"
        case .gableEnd: "Gable end"
        case .tree: "Tree"
        case .shrub: "Shrub"
        case .terrain: "Terrain"
        }
    }
    var icon: String {
        switch self {
        case .block: "cube"
        case .cylinder: "cylinder"
        case .fillet: "rectangle.roundedtop"
        case .chamfer: "octagon"
        case .shell: "square.on.square"
        case .extrude: "square.3.layers.3d.top.filled"
        case .revolve: "arrow.triangle.2.circlepath"
        case .loft: "trapezoid.and.line.vertical"
        case .sweep: "point.topleft.down.to.point.bottomright.curvepath"
        case .union: "square.on.square.fill"
        case .cut: "minus.square"
        case .intersect: "square.on.square.intersection.dashed"
        case .wall: "rectangle.split.3x1"
        case .girder: "textformat.size"
        case .crown: "lines.measurement.horizontal"
        case .gable: "house"
        case .shed: "triangle"
        case .gableEnd: "triangle.fill"
        case .tree: "tree"
        case .shrub: "leaf"
        case .terrain: "mountain.2"
        }
    }
    var usesSketch: Bool { [.extrude, .revolve, .loft, .sweep].contains(self) }
    var isBoolean: Bool { [.union, .cut, .intersect].contains(self) }
    var isBlockFamily: Bool { [.block, .fillet, .chamfer, .shell].contains(self) }
    var constructionKind: Category? {
        switch self {
        case .crown: .crown
        case .wall: .wall
        case .girder: .girder
        case .gable: .gableRoof
        case .shed: .shedRoof
        case .gableEnd: .gableEnd
        case .tree: .tree
        case .shrub: .shrub
        case .terrain: .terrain
        default: nil
        }
    }
    var detailLabel: String? {
        switch self {
        case .cylinder: "Bore radius"
        case .fillet: "Corner radius"
        case .chamfer: "Setback"
        case .shell: "Wall"
        case .loft: "Top scale"
        default: nil
        }
    }
}

struct Constraint: Codable, Equatable, Sendable {
    enum Kind: UInt32, CaseIterable, Codable, Sendable {
        case x, y, horizontal, vertical, distance, dx, dy, equal, parallel, perpendicular
        var label: String {
            switch self {
            case .x: "Fix X"
            case .y: "Fix Y"
            case .horizontal: "Horizontal"
            case .vertical: "Vertical"
            case .distance: "Length"
            case .dx: "ΔX"
            case .dy: "ΔY"
            case .equal: "Equal length"
            case .parallel: "Parallel"
            case .perpendicular: "Perpendicular"
            }
        }
        var dimension: Bool { [.x, .y, .distance, .dx, .dy].contains(self) }
        var secondEdge: Bool { [.equal, .parallel, .perpendicular].contains(self) }
    }
    var kind: Kind
    var a: Int
    var b: Int
    var c: Int = 0
    var d: Int = 0
    var value: Double = 0
    var label: String {
        let indices = kind.secondEdge ? "E\(a + 1) · E\(c + 1)" : (kind == .x || kind == .y ? "P\(a + 1)" : "E\(a + 1)")
        return "\(kind.label)  \(indices)"
    }
}

struct Finish: Codable, Equatable, Sendable {
    var name: String
    /// sRGB reflectance. Converted to linear light before shading.
    var rgb: SIMD3<Float>
    var metal: Float
    var roughness: Float
    var sampleID: UUID?
    var pattern: SurfacePattern?
    var repeatMM: Double?
    var grainAngle: Double?

    init(_ name: String, _ hex: UInt32, _ metal: Float, _ roughness: Float) {
        self.name = name
        self.rgb = SIMD3(Float(hex >> 16), Float(hex >> 8 & 255), Float(hex & 255)) / 255
        self.metal = metal
        self.roughness = roughness
    }
    static let titanium = Finish("Titanium", 0xAAB5C4, 0.84, 0.32)
    static let alloy = Finish("Aluminum", 0xDBE2EB, 0.89, 0.26)
    static let graphite = Finish("Graphite", 0x404D60, 0.74, 0.34)
    static let copper = Finish("Copper", 0xE29364, 0.86, 0.25)
    static let brass = Finish("Brass", 0xE9BC77, 0.88, 0.3)
    static let cobalt = Finish("Anodized blue", 0x317FDD, 0.78, 0.29)
    static let pearl = Finish("Porcelain", 0xEEEDE9, 0.08, 0.41)
    static let rubber = Finish("Rubber", 0x232731, 0.03, 0.79)
    static let plaster = Finish("Plaster", 0xD8D1C8, 0.02, 0.84)

}

struct Feature: Identifiable, Codable, Equatable, Sendable {
    var id: PartID = .random(in: 1...9_007_199_254_740_991)
    var name: String
    var operation: Operation
    var size = Point3(60, 40, 20)
    var origin = Point3.zero
    var rotation: Double = 0
    var scale: Double = 1
    var parameter: Double = 0
    var shift = Point2.zero
    var profile: [Point2] = []
    var constraints: [Constraint] = []
    var left: PartID = 0
    var right: PartID = 0
    var group: PartID?
    var finish: Finish = .titanium
    var visible = true
    var component: Component?
    var downlight: Double?
    var detailLevel: PartID?
    var upholstery: Bool?
    var grade: GradeGrid?
    var mount: OpeningMount?

    var levelID: PartID? { component?.level ?? detailLevel }

    var inputs: [PartID] { operation.isBoolean ? [left, right] : [] }
    var radians: Double { (rotation / 90) * (.pi / 2) }

    static func make(_ op: Operation, origin: Point3 = .zero) -> Feature {
        var f = Feature(name: op.title, operation: op, origin: origin)
        switch op {
        case .cylinder: f.size = Point3(20, 20, 30)
        case .fillet, .chamfer: f.parameter = 5
        case .shell: f.parameter = 2
        case .extrude, .loft, .sweep:
            f.profile = [Point2(-25, -15), Point2(25, -15), Point2(25, 15), Point2(-25, 15)]
            if op == .loft { f.parameter = 0.6 }
            if op == .sweep { f.shift = Point2(10, 4) }
        case .revolve:
            f.profile = [Point2(8, 0), Point2(24, 0), Point2(24, 6), Point2(16, 6), Point2(12, 24), Point2(8, 24)]
        default: break
        }
        return f
    }
}

struct Assembly: Identifiable, Codable, Equatable, Sendable {
    var id: PartID = .random(in: 1...9_007_199_254_740_991)
    var name: String
    var fixture: Bool?
}

struct Project: Codable, Equatable, Sendable {
    var name = "Untitled"
    var groups: [Assembly] = []
    var features: [Feature] = []
    var building: Building?
    var looks: [Look]?
    var samples: [SurfaceSample]?
    var pricing: FinishPricing?
    var stations: [ViewStation]?
    var drawings: DrawingBook?
    var tracing: Tracing?
    var template: ProjectTemplate?

    subscript(id: PartID) -> Feature? { features.first { $0.id == id } }
    var visibleCount: Int { features.lazy.filter(\.visible).count }

    func validate() throws {
        try check(
            name.count <= 256 && groups.count <= 8192 && features.count <= 8192, "Document exceeds supported limits.")
        try building?.validate()
        try pricing?.validate()
        try drawings?.validate()
        if let tracing {
            try tracing.validate()
            try check(
                building?.levels.contains(where: { $0.id == tracing.level }) == true, "Missing plan reference level.")
        }
        if let stations {
            try check(
                stations.count <= 64 && Set(stations.map(\.id)).count == stations.count, "Invalid walkthrough views.")
            for station in stations { try station.validate() }
        }
        let swatches = samples ?? []
        let sampleIDs = Set(swatches.map(\.id))
        try check(
            sampleIDs.count == swatches.count && swatches.count <= 16
                && swatches.reduce(0) { $0 + $1.data.count } <= 12 * 1024 * 1024,
            "A model supports 16 custom surface samples totaling up to 12 MB.")
        func validFinish(_ finish: Finish) throws {
            try finish.validate()
            if let id = finish.sampleID { try check(sampleIDs.contains(id), "Missing material image.") }
        }
        if let looks {
            try check(looks.count <= 24 && Set(looks.map(\.id)).count == looks.count, "Invalid configuration list.")
            for look in looks {
                try check(
                    (1...100).contains(look.name.count) && look.changes.count <= 8192
                        && Set(look.changes.map(\.id)).count == look.changes.count, "Invalid configuration.")
                for change in look.changes { try validFinish(change.finish) }
            }
        }
        let groupIDs = Set(groups.map(\.id))
        try check(
            !groupIDs.contains(0) && groupIDs.count == groups.count
                && groups.allSatisfy { (1...256).contains($0.name.count) }, "Invalid assembly list.")
        var ids = Set<PartID>()
        var lampCount = 0
        var points = 0
        var rules = 0
        for f in features {
            try check(
                (1...256).contains(f.name.count) && f.id != 0 && !ids.contains(f.id), "Invalid or duplicate feature.")
            if let group = f.group { try check(groupIDs.contains(group), "Unknown assembly.") }
            if let l = f.detailLevel {
                try check(
                    f.component == nil && building?.levels.contains(where: { $0.id == l }) == true,
                    "Missing detail level.")
            }
            try check((f.operation == .terrain) == (f.grade != nil), "A terrain feature needs a grade grid.")
            if let grid = f.grade {
                try grid.validate()
                points += grid.elevations.count
            }
            if let power = f.downlight {
                lampCount += 1
                try check(
                    lampCount <= 16 && (0.01...16).contains(power)
                        && (f.operation == .block || (f.operation == .cylinder && f.parameter == 0)),
                    "Use up to 16 underside lights on blocks or solid cylinders with strength from 0.01 to 16.")
            }
            if let c = f.component {
                try check(building?.levels.contains(where: { $0.id == c.level }) == true, "Missing component level.")
                let tracedFloor = c.category.planarFinish && f.operation == .extrude
                try check(
                    (c.category.operation == f.operation || tracedFloor) && f.scale == 1 && c.openings.count <= 64
                        && (f.operation == .wall || c.openings.isEmpty), "Invalid construction feature.")
                if c.category.plant {
                    try check(f.size.x == f.size.y, "Planting spread must be circular.")
                }
                if c.category.roof {
                    try check(f.parameter > 0, "Roof build-up must be positive.")
                }
                try check(Set(c.openings.map(\.id)).count == c.openings.count, "Duplicate opening identifier.")
                for o in c.openings {
                    try check(
                        o.start.isFinite && o.width.isFinite && o.height.isFinite && o.sill.isFinite
                            && (o.kind == .window || o.sill == 0), "Invalid door or window coordinates.")
                }
                points += c.openings.count * 2
            } else {
                try check(
                    f.operation.constructionKind == nil,
                    "Missing construction data.")
            }
            if f.operation.isBoolean {
                try check(
                    ids.contains(f.left) && ids.contains(f.right) && f.left != f.right,
                    "Boolean inputs must be two different earlier features.")
            } else {
                try check(f.left == 0 && f.right == 0, "Unexpected dependency.")
            }
            ids.insert(f.id)
            points += f.profile.count
            rules += f.constraints.count
            try check(
                f.profile.count <= 2048 && f.constraints.count <= 512 && points <= 1_000_000 && rules <= 262_144,
                "Sketch data exceeds the document limit.")
            try check(
                f.operation.usesSketch ? f.profile.count >= 3 : f.profile.isEmpty && f.constraints.isEmpty,
                "Invalid profile for \(f.name).")
            for rule in f.constraints {
                try check(
                    [rule.a, rule.b, rule.c, rule.d].allSatisfy(f.profile.indices.contains) && rule.value.isFinite,
                    "Invalid constraint in \(f.name).")
            }
            try validFinish(f.finish)
            try check(
                (0...2).allSatisfy { abs(f.size[$0]) <= 1e9 && abs(f.origin[$0]) <= 1e9 }
                    && abs(f.rotation) <= 36_000_000 && (1e-6...1e6).contains(f.scale)
                    && abs(f.parameter) <= 1e9 && abs(f.shift.x) <= 1e9 && abs(f.shift.y) <= 1e9
                    && f.profile.allSatisfy { abs($0.x) <= 1e9 && abs($0.y) <= 1e9 },
                "Parameters outside the numeric domain.")
        }
        try validatedMounts()
    }
}

extension Double {
    func display(_ precision: Int = 3) -> String {
        formatted(
            .number.locale(Locale(identifier: "en_US")).grouping(.never).precision(.fractionLength(0...precision)))
    }
}
extension Duration {
    var milliseconds: Double { Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15 }
}
