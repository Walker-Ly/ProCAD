import Foundation
import simd

enum DrawingUnits: String, Codable, CaseIterable, Sendable {
    case metric = "Metric"
    case imperial = "Feet & inches"

    static let projectDefault: Self = .imperial
    func length(_ mm: Double) -> String {
        if self == .metric { return mm.display(2) + " mm" }
        guard mm.isFinite && abs(mm) <= 1e12 else { return "Out of range" }
        let total = Int((abs(mm) * 16 / 25.4).rounded())
        let sign = mm < 0 && total > 0 ? "−" : ""
        var numerator = total % 16
        var denominator = 16
        while numerator > 0 && numerator.isMultiple(of: 2) {
            numerator /= 2
            denominator /= 2
        }
        let fraction = numerator > 0 ? " \(numerator)/\(denominator)" : ""
        return "\(sign)\(total/192)′ \(total/16%12)\(fraction)″"
    }
    /// Bare numbers are mm in metric mode and decimal feet in imperial mode.
    /// Explicit mm, cm, m, ft, in, single/double primes work in both modes.
    func parse(_ raw: String) throws -> Double {
        let invalid = CADFailure("Enter a length such as 2400 mm, 8' 6 1/2\" or 100 in.")
        var text = raw.lowercased().replacingOccurrences(of: "′", with: "'").replacingOccurrences(of: "″", with: "\"")
            .replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "ft", with: "'").replacingOccurrences(of: "in", with: "\"")
            .trimmingCharacters(in: .whitespaces)
        let sign = text.hasPrefix("-") ? -1.0 : 1.0
        if sign < 0 { text.removeFirst() }
        func decimal(_ value: String) throws -> Double {
            guard let n = Double(value.trimmingCharacters(in: .whitespaces)), n.isFinite, n >= 0, n <= 1e9 else {
                throw invalid
            }
            return n
        }
        if text.contains("'") || text.contains("\"") {
            let parts = text.components(separatedBy: "'")
            guard parts.count <= 2 else { throw invalid }
            let feet = parts.count == 2 ? try decimal(parts[0]) : 0
            var part = parts.last!.trimmingCharacters(in: .whitespaces)
            if part.hasPrefix("-") && parts.count == 2 { part.removeFirst() }
            if part.hasSuffix("\"") { part.removeLast() }
            let tokens = part.split(whereSeparator: \.isWhitespace).map(String.init)
            guard tokens.count <= 2 && (!tokens.isEmpty || parts.count == 2) else { throw invalid }
            var inches = 0.0
            if let last = tokens.last, last.contains("/") {
                let f = last.components(separatedBy: "/")
                guard f.count == 2, let a = Int(f[0]), let b = Int(f[1]), a >= 0, a < b, b <= 4096 else {
                    throw invalid
                }
                inches = Double(a) / Double(b)
                if tokens.count == 2 { inches += try decimal(tokens[0]) }
            } else if let last = tokens.last {
                guard tokens.count == 1 else { throw invalid }
                inches = try decimal(last)
            }
            guard parts.count == 1 || inches < 12 else { throw invalid }
            return sign * (feet * 304.8 + inches * 25.4)
        }
        for (suffix, scale) in [("mm", 1.0), ("cm", 10), ("m", 1000)] where text.hasSuffix(suffix) {
            return try decimal(String(text.dropLast(suffix.count))) * sign * scale
        }
        return try decimal(text) * sign * (self == .imperial ? 304.8 : 1)
    }
}

struct Level: Codable, Sendable, Equatable, Identifiable {
    var id: PartID = .random(in: 1...9_007_199_254_740_991)
    var name: String
    var elevation: Double
}

enum Category: String, Codable, CaseIterable, Identifiable, Sendable {
    case wall = "Wall"
    case slab = "Slab"
    case footing = "Footing"
    case column = "Column"
    case beam = "Beam"
    case girder = "I-beam"
    case joist = "Joist"
    case stud = "Stud"
    case counter = "Counter"
    case cabinet = "Cabinet"
    case flooring = "Flooring"
    case crown = "Crown"
    case backsplash = "Backsplash"
    case hardware = "Hardware"
    case baseboard = "Baseboard"
    case gableRoof = "Gable roof"
    case shedRoof = "Shed roof"
    case gableEnd = "Gable end"
    case cladding = "Cladding"
    case soffit = "Soffit"
    case deck = "Deck"
    case fence = "Fence"
    case retainingWall = "Retaining wall"
    case paving = "Paving"
    case lawn = "Lawn"
    case bed = "Planting bed"
    case tree = "Tree"
    case shrub = "Shrub"
    case hedge = "Hedge"
    case furniture = "Furniture"
    case ceiling = "Ceiling"
    case glazing = "Glazing"
    case doorLeaf = "Door leaf"
    case terrain = "Terrain"
    var id: String { rawValue }
    var plural: String {
        switch self {
        case .cladding, .flooring, .paving, .furniture, .hardware, .crown, .glazing, .terrain: rawValue
        case .doorLeaf: "Door leaves"
        case .backsplash: "Backsplashes"
        default: rawValue + "s"
        }
    }
    var icon: String {
        switch self {
        case .wall: "rectangle.split.3x1"
        case .slab: "square.3.layers.3d.bottom.filled"
        case .footing: "square.stack.3d.down.right"
        case .column: "building.columns"
        case .beam: "rectangle"
        case .girder: "textformat.size"
        case .joist: "rectangle.split.3x1"
        case .stud: "rectangle.split.3x1.fill"
        case .counter: "rectangle.bottomhalf.filled"
        case .cabinet: "cabinet"
        case .flooring: "square.grid.3x3"
        case .crown: "lines.measurement.horizontal"
        case .backsplash: "rectangle.grid.3x2"
        case .hardware: "slider.horizontal.below.rectangle"
        case .baseboard: "rectangle.bottomthird.inset.filled"
        case .gableRoof: "house"
        case .shedRoof: "triangle"
        case .gableEnd: "triangle.fill"
        case .cladding: "rectangle.split.3x1"
        case .soffit: "rectangle.topthird.inset.filled"
        case .deck: "rectangle.split.3x3"
        case .fence: "rectangle.split.3x1.fill"
        case .retainingWall: "rectangle.grid.3x2"
        case .paving: "square.grid.3x3"
        case .lawn: "leaf"
        case .bed: "square.dashed"
        case .tree: "tree"
        case .shrub: "leaf.fill"
        case .hedge: "rectangle.fill"
        case .furniture: "sofa"
        case .ceiling: "light.recessed"
        case .glazing: "rectangle.portrait.split.2x1"
        case .doorLeaf: "door.left.hand.open"
        case .terrain: "mountain.2"
        }
    }
    var lengthwise: Bool {
        [.wall, .beam, .girder, .joist, .crown, .baseboard, .backsplash, .cladding, .fence, .hedge, .retainingWall]
            .contains(self)
    }
    var roof: Bool { self == .gableRoof || self == .shedRoof }
    var plant: Bool { self == .tree || self == .shrub }
    var exterior: Bool { roof || [.gableEnd, .cladding, .soffit, .deck, .glazing, .doorLeaf].contains(self) }
    var landscape: Bool { plant || [.bed, .hedge, .lawn, .paving, .fence, .retainingWall, .terrain].contains(self) }
    var interior: Bool {
        [.counter, .cabinet, .flooring, .crown, .backsplash, .hardware, .baseboard, .furniture, .ceiling].contains(self)
    }
    var planarFinish: Bool { [.flooring, .deck, .paving, .lawn, .bed, .ceiling, .soffit].contains(self) }
    var walkSurface: Bool { [.flooring, .slab, .deck, .paving, .lawn, .bed, .terrain].contains(self) }
    var defaults: Point3 {
        switch self {
        case .wall: Point3(4000, 150, 2700)
        case .slab: Point3(6000, 4000, 150)
        case .footing: Point3(800, 800, 300)
        case .column: Point3(250, 250, 2700)
        case .beam: Point3(4000, 140, 300)
        case .girder: Point3(5000, 180, 320)
        case .joist: Point3(3600, 38, 235)
        case .stud: Point3(38, 89, 2400)
        case .counter: Point3(2400, 650, 30)
        case .cabinet: Point3(600, 18, 720)
        case .flooring: Point3(6000, 4000, 15)
        case .crown: Point3(2800, 85, 110)
        case .backsplash: Point3(2400, 16, 550)
        case .hardware: Point3(160, 30, 12)
        case .baseboard: Point3(3000, 18, 100)
        case .gableRoof: Point3(8800, 6400, 1600)
        case .shedRoof: Point3(5800, 3600, 630)
        case .gableEnd: Point3(150, 6400, 1600)
        case .cladding: Point3(4000, 24, 2700)
        case .soffit: Point3(4000, 500, 22)
        case .deck: Point3(4500, 3200, 38)
        case .fence: Point3(4200, 65, 1800)
        case .retainingWall: Point3(4200, 240, 830)
        case .paving: Point3(4000, 1200, 65)
        case .lawn: Point3(7200, 5000, 80)
        case .bed: Point3(3600, 1100, 105)
        case .tree: Point3(3400, 3400, 4650)
        case .shrub: Point3(900, 900, 800)
        case .hedge: Point3(3200, 520, 1150)
        case .furniture: Point3(1750, 840, 740)
        case .ceiling: Point3(6000, 4000, 18)
        case .glazing: Point3(1450, 10, 1280)
        case .doorLeaf: Point3(870, 46, 2110)
        case .terrain: Point3(18000, 12000, 1000)
        }
    }
    var basis: Basis {
        switch self {
        case .wall, .counter, .cabinet, .flooring, .backsplash: .area
        case .slab, .footing: .volume
        case .column, .hardware: .count
        case .beam, .girder, .joist, .stud, .crown, .baseboard: .length
        case .gableRoof, .shedRoof, .gableEnd, .cladding, .soffit, .deck, .paving, .lawn, .bed, .ceiling, .glazing,
            .terrain:
            .area
        case .tree, .shrub, .furniture, .doorLeaf: .count
        case .fence, .hedge: .length
        case .retainingWall: .volume
        }
    }
    var finish: Finish {
        switch self {
        case .wall: .plaster
        case .slab, .footing: Finish("Concrete", 0xA8A9AA, 0.04, 0.86)
        case .girder: .graphite
        case .counter: .calacatta
        case .cabinet: .walnut
        case .flooring: .oakBoards
        case .crown, .baseboard: .pearl
        case .hardware: .brass
        case .backsplash: .metro
        case .gableRoof, .shedRoof: .seam
        case .gableEnd, .cladding, .fence: .cedar
        case .soffit, .ceiling: .cream
        case .deck: .teak
        case .retainingWall: .masonry
        case .paving: .sandstone
        case .lawn: .lawn
        case .bed: .mulch
        case .tree: .olive
        case .shrub, .hedge: .boxwood
        case .furniture: .linenFabric
        case .glazing: .glass
        case .doorLeaf: .oak
        case .terrain: .meadow
        default: Finish("Timber", 0xCB986C, 0.04, 0.62)
        }
    }
    var operation: Operation {
        switch self {
        case .wall, .cladding: .wall
        case .girder: .girder
        case .crown: .crown
        case .gableRoof: .gable
        case .shedRoof: .shed
        case .gableEnd: .gableEnd
        case .tree: .tree
        case .shrub: .shrub
        case .terrain: .terrain
        default: .block
        }
    }
}
struct Aperture: Identifiable, Codable, Sendable, Equatable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case door = "Door"
        case window = "Window"
    }
    var id = UUID()
    var kind: Kind
    var start: Double
    var width: Double
    var height: Double
    var sill: Double
}
struct Component: Codable, Sendable, Equatable {
    var category: Category
    var level: PartID
    var openings: [Aperture] = []
}
struct Building: Codable, Sendable, Equatable {
    var levels: [Level] = [Level(name: "Level 1", elevation: 0)]
    var units = DrawingUnits.projectDefault
    var rates: [Rate] = []
    func validate() throws {
        try check(
            (1...128).contains(levels.count) && Set(levels.map(\.id)).count == levels.count, "Invalid building levels.")
        for level in levels {
            try check(
                level.id != 0 && (1...100).contains(level.name.count) && abs(level.elevation) <= 1e8,
                "Invalid level name or elevation.")
        }
        try check(Set(rates.map(\.category)).count == rates.count, "Duplicate unit rate.")
        for price in rates {
            try check(
                (0...1e9).contains(price.unitPrice) && (0...100).contains(price.wastePercent),
                "Use nonnegative rates and a waste allowance between 0 and 100 percent.")
        }
    }
}

extension Feature {
    static func part(_ category: Category, level: Level) -> Feature {
        var f = Feature(
            name: category.rawValue, operation: category.operation, size: category.defaults,
            origin: Point3(0, 0, level.elevation), finish: category.finish,
            component: Component(category: category, level: level.id))
        if category == .girder {
            f.parameter = 9
            f.shift.x = 16
        }
        if category == .slab { f.origin.z -= f.size.z }
        if category == .terrain { f.grade = GradeGrid() }
        if [.lawn, .paving, .bed, .deck].contains(category) { f.origin.z -= f.size.z }
        if category.roof { f.parameter = 150 }
        if category.roof || [.soffit, .gableEnd, .ceiling].contains(category) { f.origin.z += 2700 }
        if category == .counter { f.origin.z += 880 }
        if category == .glazing { f.origin.z += 820 }
        if category == .crown { f.origin.z += 2590 }
        if category == .backsplash { f.origin.z += 910 }
        if category == .footing { f.origin.z -= f.size.z + 150 }
        if [.beam, .joist, .girder].contains(category) { f.origin.z += 2700 }
        return f
    }
    var direction: Point2 {
        let q = rotation / 90
        if q.isFinite && abs(q) < 1e7 && q.rounded() == q {
            return [Point2(1, 0), Point2(0, 1), Point2(-1, 0), Point2(0, -1)][(Int(q) % 4 + 4) % 4]
        }
        return Point2(cos(radians), sin(radians))
    }
    var xy: Point2 { Point2(origin.x, origin.y) }
    var slopedArea: Double { size.x * hypot(size.y, size.z * (operation == .gable ? 2 : 1)) }
    var roofPitch: Double { size.z / size.y * (operation == .gable ? 2 : 1) }
    func componentArea(_ volume: Double) -> Double {
        guard let c = component?.category else { return 0 }
        if c.roof { return slopedArea }
        if c == .terrain { return size.x * size.y }
        if c == .gableEnd { return size.y * size.z / 2 }
        if c.planarFinish { return volume / size.z }
        if operation == .wall || c == .backsplash || c == .glazing { return volume / size.y }
        return volume / size.min()
    }
    var start: Point2 { xy - direction * size.x * 0.5 }
    var end: Point2 { xy + direction * size.x * 0.5 }
    func footprint(from a: Double = 0, to b: Double? = nil) -> [Point2] {
        let delta = Point2(-direction.y, direction.x) * size.y * 0.5
        let left = start + direction * a
        let right = start + direction * (b ?? size.x)
        return [left - delta, right - delta, right + delta, left + delta]
    }
    mutating func anchor(_ a: Point2, _ b: Point2) {
        let mid = (a + b) / 2
        let delta = b - a
        origin.x = mid.x
        origin.y = mid.y
        if component?.category.lengthwise == true {
            size.x = simd_length(delta)
            rotation = atan2(delta.y, delta.x) * 180 / .pi
        } else {
            size.x = abs(delta.x)
            size.y = abs(delta.y)
            rotation = 0
        }
    }
}

extension Project {
    var units: DrawingUnits { building?.units ?? .metric }
    mutating func setElevation(_ id: PartID, to value: Double) throws {
        guard var site = building, let i = site.levels.firstIndex(where: { $0.id == id }) else {
            throw CADFailure("No such level.")
        }
        let delta = value - site.levels[i].elevation
        site.levels[i].elevation = value
        for index in features.indices where features[index].levelID == id { features[index].origin.z += delta }
        building = site
        try validate()
    }
    mutating func put(_ feature: Feature) {
        var next = feature
        if let i = features.firstIndex(where: { $0.id == next.id }) {
            features[i] = next
            return
        }
        if let role = next.component?.category, next.group == nil {
            let name = role.plural
            let group = groups.first { $0.name == name } ?? Assembly(name: name)
            if !groups.contains(where: { $0.id == group.id }) { groups.append(group) }
            next.group = group.id
            if next.name == role.rawValue {
                next.name += " " + String(features.filter { $0.component?.category == role }.count + 1)
            }
        }
        features.append(next)
    }
}

enum Basis: String, Codable, Sendable {
    case count, length, area, volume
    func symbol(_ units: DrawingUnits) -> String {
        switch self {
        case .count: "ea"
        case .length: units == .metric ? "m" : "ft"
        case .area: units == .metric ? "m²" : "ft²"
        case .volume: units == .metric ? "m³" : "yd³"
        }
    }
    func factor(_ units: DrawingUnits) -> Double {
        switch self {
        case .count: 1
        case .length: units == .metric ? 1000 : 304.8
        case .area: units == .metric ? 1e6 : 304.8 * 304.8
        case .volume: units == .metric ? 1e9 : 914.4 * 914.4 * 914.4
        }
    }
}
struct Rate: Codable, Equatable, Sendable {
    var category: Category
    var units: DrawingUnits
    var unitPrice: Double
    var wastePercent: Double
}
struct LedgerLine: Identifiable, Equatable, Sendable {
    var id: Category { category }
    var category: Category
    var count = 0
    var quantity = 0.0
    var volume = 0.0
    var doorCount = 0
    var windowCount = 0
    var rate: Rate?
    var orderQuantity: Double { quantity * (1 + (rate?.wastePercent ?? 0) / 100) }
    var cost: Double? { rate.map { $0.unitPrice * orderQuantity } }
}
struct Ledger: Sendable {
    var lines: [LedgerLine]
    var units: DrawingUnits
    var subtotal: Double { lines.reduce(0) { $0 + ($1.cost ?? 0) } }
    var missing: Int { lines.filter { $0.rate == nil }.count }

    init(project: Project, scene: KernelScene, level: PartID? = nil, visibleOnly: Bool = true) {
        let display = project.units
        units = display
        var rows: [Category: LedgerLine] = [:]
        for f in project.features where f.visible || !visibleOnly {
            guard let c = f.component, level == nil || c.level == level, let body = scene.body(f.id) else { continue }
            let cat = c.category
            var row = rows[cat] ?? LedgerLine(category: cat)
            row.count += 1
            row.doorCount += c.openings.filter { $0.kind == .door }.count
            row.windowCount += c.openings.filter { $0.kind == .window }.count
            row.volume += body.volume / Basis.volume.factor(display)
            let base: Double
            switch cat.basis {
            case .area:
                base = f.componentArea(body.volume)
            case .length: base = cat == .stud ? f.size.z : f.size.x
            case .count: base = 1
            case .volume: base = body.volume
            }
            row.quantity += base / cat.basis.factor(display)
            if var rate = project.building?.rates.first(where: { $0.category == cat }) {
                rate.unitPrice *= cat.basis.factor(display) / cat.basis.factor(rate.units)
                rate.units = display
                row.rate = rate
            }
            rows[cat] = row
        }
        lines = Category.allCases.compactMap { rows[$0] }
    }
    func csv() -> Data {
        var out =
            "Category,Count,Net quantity,Unit,Allowance percent,Order quantity,Unit price USD,Extended USD,Volume (\(Basis.volume.symbol(units))),Doors,Windows\r\n"
        for row in lines {
            let price = row.rate.map { $0.unitPrice.display(6) } ?? ""
            let fields = [
                row.category.rawValue, String(row.count), row.quantity.display(6), row.category.basis.symbol(units),
                (row.rate?.wastePercent ?? 0).display(), row.orderQuantity.display(6), price,
                row.cost?.display(2) ?? "",
                row.volume.display(6), String(row.doorCount), String(row.windowCount),
            ]
            out += fields.joined(separator: ",") + "\r\n"
        }
        return Data(out.utf8)
    }
}

/// Centroidal properties of ideal prismatic members, in mm² and mm⁴.
struct SectionProperties: Equatable {
    let area: Double
    let ix: Double
    let iy: Double
    init?(_ f: Feature) {
        guard let category = f.component?.category, [.beam, .girder, .joist, .column, .stud].contains(category) else {
            return nil
        }
        let vertical = category == .column || category == .stud
        let b = vertical ? f.size.x : f.size.y
        let h = vertical ? f.size.y : f.size.z
        if category == .girder {
            let t = f.parameter
            let e = f.shift.x
            let webHeight = h - 2 * e
            area = 2 * b * e + t * webHeight
            ix = (b * h * h * h - (b - t) * webHeight * webHeight * webHeight) / 12
            iy = (2 * e * b * b * b + webHeight * t * t * t) / 12
        } else {
            area = b * h
            ix = b * h * h * h / 12
            iy = h * b * b * b / 12
        }
    }
}

struct FramingRun: Sendable {
    var first: Feature
    var count: Int
    var spacing: Double
    func members() throws -> [Feature] {
        guard let c = first.component?.category, c == .stud || c == .joist else {
            throw CADFailure("Choose studs or joists.")
        }
        try check(
            (1...500).contains(count) && spacing.isFinite && spacing > (c == .stud ? first.size.x : first.size.y),
            "Use 1–500 members with center spacing greater than member thickness.")
        let advance = c == .stud ? first.direction : Point2(-first.direction.y, first.direction.x)
        return (0..<count).map { i in
            var f = first
            f.id = .random(in: 1...9_007_199_254_740_991)
            let move = advance * (spacing * Double(i))
            f.origin.x += move.x
            f.origin.y += move.y
            f.name = first.name + " " + String(i + 1)
            return f
        }
    }
}
