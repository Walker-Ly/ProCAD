import CoreGraphics
import Foundation
import simd

/// Bluebook. Persist drawing intent and references to the model. All visible
/// linework, fills, section caps and schedules are rebuilt from a snapshot.
enum DrawingKind: String, Codable, Sendable, CaseIterable, Identifiable {
    case floor = "Floor plan"
    case interiors = "Finish plan"
    case ceiling = "Reflected ceiling"
    case roof = "Roof plan"
    case site = "Site & planting"
    case grading = "Grading plan"
    case south = "South elevation"
    case east = "East elevation"
    case north = "North elevation"
    case west = "West elevation"
    case sectionA = "Section A–A"
    case sectionB = "Section B–B"
    case top = "Top view"
    var id: String { rawValue }
    var code: String {
        switch self {
        case .floor: "A-101"
        case .interiors: "I-101"
        case .ceiling: "I-102"
        case .roof: "A-102"
        case .site: "L-101"
        case .grading: "L-102"
        case .south: "A-201"
        case .east: "A-202"
        case .north: "A-203"
        case .west: "A-204"
        case .sectionA: "A-301"
        case .sectionB: "A-302"
        case .top: "M-101"
        }
    }
    var side: UInt32 {
        switch self {
        case .south, .sectionA: 1
        case .east, .sectionB: 2
        case .north: 3
        case .west: 4
        case .ceiling: 5
        default: 0
        }
    }
    var hasCut: Bool { [.floor, .interiors, .sectionA, .sectionB, .ceiling].contains(self) }
    var plan: Bool { side == 0 || side == 5 }
    var elevation: Bool { [.north, .east, .south, .west].contains(self) }
    var axis: String {
        switch self {
        case .sectionA: "Cut at Y"
        case .sectionB: "Cut at X"
        default: "Cut height"
        }
    }
    var levelSpecific: Bool { [.floor, .interiors, .ceiling].contains(self) }
    var symbol: String {
        switch self {
        case .south, .east, .west, .north: "house"
        case .sectionA, .sectionB: "scissors"
        case .interiors: "paintpalette"
        case .site: "tree"
        case .grading: "mountain.2"
        case .ceiling: "light.recessed"
        case .roof: "triangle"
        default: "square.split.2x2"
        }
    }
}

enum SheetStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    case ink = "Technical"
    case blueprint = "Blueprint"
    case finish = "Color plan"
    var id: String { rawValue }
}
enum PaperSize: String, Codable, Sendable, CaseIterable, Identifiable {
    case tabloid = "17 × 11 in"
    case archC = "24 × 18 in"
    case archD = "36 × 24 in"
    case a3 = "A3"
    case a1 = "A1"
    var id: String { rawValue }
    var size: CGSize {
        switch self {
        case .tabloid: CGSize(width: 1224, height: 792)
        case .archC: CGSize(width: 1728, height: 1296)
        case .archD: CGSize(width: 2592, height: 1728)
        case .a3: CGSize(width: 420 * 72 / 25.4, height: 297 * 72 / 25.4)
        case .a1: CGSize(width: 841 * 72 / 25.4, height: 594 * 72 / 25.4)
        }
    }
}
enum SheetLayer: String, Codable, CaseIterable, Identifiable, Sendable {
    case walls = "Walls"
    case structure = "Structure"
    case roofs = "Roof & ceiling"
    case floors = "Floor finishes"
    case interiors = "Interiors"
    case details = "Other solids"
    case hardscape = "Hardscape"
    case plants = "Planting"
    case terrain = "Grade & contours"
    case underlay = "Plan reference"
    case tally = "2D takeoff"
    case marks = "Annotations"
    var id: String { rawValue }
    var dxf: String {
        switch self {
        case .walls: "A-WALL"
        case .structure: "S-FRAM"
        case .roofs: "A-ROOF"
        case .floors: "I-FLOR"
        case .interiors: "I-FURN"
        case .details: "G-MODL"
        case .hardscape: "L-HARD"
        case .plants: "L-PLNT"
        case .terrain: "C-TOPO"
        case .underlay: "G-REF"
        case .tally: "G-QTO"
        case .marks: "G-ANNO"
        }
    }
    init(_ f: Feature) {
        guard let c = f.component?.category else {
            self = .details
            return
        }
        switch c {
        case .wall, .cladding, .gableEnd, .glazing, .doorLeaf: self = .walls
        case .gableRoof, .shedRoof, .ceiling, .soffit: self = .roofs
        case .flooring: self = .floors
        case .tree, .shrub, .hedge: self = .plants
        case .terrain: self = .terrain
        case .bed, .lawn, .paving, .fence, .retainingWall, .deck: self = .hardscape
        default: self = c.interior ? .interiors : .structure
        }
    }
}

struct DraftPin: Codable, Equatable, Sendable {
    enum Reference: String, Codable, Sendable { case start, end, corner, openingStart, openingEnd, center }
    var position: Point2
    var body: PartID?
    var reference: Reference?
    var corner: Int?
    var opening: UUID?
    init(_ point: Point2, body: PartID? = nil, reference: Reference? = nil, corner: Int? = nil, opening: UUID? = nil) {
        self.position = point
        self.body = body
        self.reference = reference
        self.corner = corner
        self.opening = opening
    }
    func resolve(_ project: Project) -> Point2? {
        guard let body, let reference else { return position }
        guard let f = project[body] else { return nil }
        switch reference {
        case .start: return f.start
        case .end: return f.end
        case .center: return f.xy
        case .corner:
            guard let corner, (0...3).contains(corner) else { return nil }
            return f.footprint()[corner]
        case .openingStart, .openingEnd:
            guard let opening, let hole = f.component?.openings.first(where: { $0.id == opening }) else { return nil }
            return f.start + f.direction * (hole.start + (reference == .openingEnd ? hole.width : 0))
        }
    }
}
struct DraftMark: Identifiable, Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case line = "Line"
        case rectangle = "Rectangle"
        case circle = "Circle"
        case dimension = "Aligned"
        case horizontal = "Horizontal"
        case vertical = "Vertical"
        case note = "Text"
        case leader = "Leader"
        case area = "Area"
        case cloud = "Revision"
        var id: String { rawValue }
        var dimension: Bool { [.dimension, .horizontal, .vertical].contains(self) }
        var needsText: Bool { self == .leader || self == .note }
        var symbol: String {
            switch self {
            case .line: "line.diagonal"
            case .rectangle: "rectangle"
            case .circle: "circle"
            case .dimension: "ruler"
            case .horizontal: "arrow.left.and.right"
            case .vertical: "arrow.up.and.down"
            case .note: "textformat"
            case .leader: "arrow.up.left"
            case .area: "square.dashed"
            case .cloud: "cloud"
            }
        }
    }
    var id = UUID()
    var kind: Kind
    var a: DraftPin
    var b: DraftPin
    var text = ""
    var offset = 17.0  // paper points for a dimension, signed
    var dashed = false
    func points(_ project: Project) -> (Point2, Point2, Bool) {
        let x = a.resolve(project)
        let y = b.resolve(project)
        return (x ?? a.position, y ?? b.position, x == nil || y == nil)
    }
    func dimension(_ project: Project) -> Double {
        let (x, y, _) = points(project)
        switch kind {
        case .horizontal: return abs(x.x - y.x)
        case .vertical: return abs(x.y - y.y)
        case .area: return abs((x.x - y.x) * (x.y - y.y))
        default: return simd_distance(x, y)
        }
    }
    func validate() throws {
        for pin in [a, b] {
            try check(
                abs(pin.position.x) <= 1e9 && abs(pin.position.y) <= 1e9 && (pin.body == nil) == (pin.reference == nil),
                "A drawing attachment is invalid.")
            if pin.reference == .corner { try check((0...3).contains(pin.corner ?? -1), "Invalid corner reference.") }
            if pin.reference == .openingStart || pin.reference == .openingEnd {
                try check(pin.opening != nil, "Missing opening reference.")
            }
        }
        try check(
            text.count <= 190 && abs(offset) <= 240
                && (!kind.needsText || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
            "Set a label up to 190 characters and a valid drawing offset.")
    }
}

struct DrawingPage: Codable, Equatable, Sendable, Identifiable {
    var kind: DrawingKind
    var levelID: PartID?
    var cut: Double
    var hidden: [SheetLayer] = []
    var number: String
    var subtitle = ""
    var scale: Double = 0  // auto-fit
    var annotations: [DraftMark] = []
    var tally: [TallyItem]?
    var showDimensions = true
    var showTags = true
    var showHatch = true
    var showRooms = true
    var visibleOnly = true
    var showSwings = false
    var id: String { kind.code + "-" + String(levelID ?? 0) }
    init(kind: DrawingKind, level: Level? = nil) {
        self.kind = kind
        number = kind.code
        levelID = kind.levelSpecific ? level?.id : nil
        cut = kind == .floor || kind == .interiors ? 1200 : (kind == .ceiling ? 1750 : 0)
        if kind.elevation || kind == .sectionA || kind == .sectionB { hidden = [.plants, .hardscape] }
        if kind == .floor || kind == .interiors || kind == .ceiling { hidden = [.plants, .hardscape, .roofs] }
        if kind == .ceiling { hidden = [.plants, .hardscape] }
        if kind == .roof { hidden = [.plants, .hardscape, .interiors, .floors] }
        if kind == .site { hidden = [.interiors, .floors] }
        if kind == .grading { hidden = SheetLayer.allCases.filter { $0 != .terrain && $0 != .marks && $0 != .tally } }
        if kind.levelSpecific || kind == .roof { hidden.append(.terrain) }
        if !hidden.contains(.underlay) { hidden.append(.underlay) }
    }
    func limit(in project: Project) -> Double {
        let z = project.building?.levels.first(where: { $0.id == levelID })?.elevation ?? 0
        switch kind {
        case .floor, .interiors: return z + cut
        case .ceiling: return -(z + cut)
        case .sectionA: return -cut
        case .sectionB: return cut
        default: return 2e9
        }
    }
    func validatesForIssue(_ project: Project) throws {
        try check(
            !annotations.contains { $0.points(project).2 },
            "A dimension or annotation lost its model attachment. Reattach or delete it before exporting.")
        try check(
            !annotations.contains { $0.kind.dimension && $0.dimension(project) < 1e-6 },
            "A dimension has collapsed. Correct it before exporting.")
    }
    func validate() throws {
        try check(
            abs(cut) <= 1e9 && (scale == 0 || (0.01...1e8).contains(scale)) && (1...32).contains(number.count)
                && subtitle.count <= 140 && annotations.count <= 2048 && Set(hidden).count == hidden.count
                && Set(annotations.map(\.id)).count == annotations.count, "Invalid drawing settings.")
        for m in annotations { try m.validate() }
        try validateTally()
    }
}

struct RoomTag: Codable, Equatable, Sendable {
    let level: PartID
    var position: Point2
    var name: String
}
extension ClearRoom {
    func contains(_ p: Point2) -> Bool {
        guard var q = points.last else { return simd_distance_squared(p, label) < 1e-6 }
        var inside = false
        for v in points {
            if (v.y > p.y) != (q.y > p.y), p.x < v.x + (q.x - v.x) * (p.y - v.y) / (q.y - v.y) { inside.toggle() }
            q = v
        }
        return inside
    }
}
struct DrawingBook: Codable, Equatable, Sendable {
    var liveBlueprint: Bool?
    var paper: PaperSize = .tabloid
    var style: SheetStyle = .ink
    var author = ""
    var client = ""
    var job = ""
    var revision = "01"
    var issue = "Design study"
    var weight = 1.0
    var pages: [DrawingPage] = []
    var roomTags: [RoomTag]?
    func tag(for room: ClearRoom, level: PartID) -> RoomTag? {
        roomTags?.first { $0.level == level && room.contains($0.position) }
    }
    mutating func label(_ room: ClearRoom, on level: PartID, name: String, at p: Point2? = nil) {
        let position = p ?? tag(for: room, level: level)?.position ?? room.label
        var tags = (roomTags ?? []).filter { $0.level != level || !room.contains($0.position) }
        if !name.isEmpty { tags.append(RoomTag(level: level, position: position, name: name)) }
        roomTags = tags
    }
    func page(_ kind: DrawingKind, level: Level?, index: Int = 0) -> DrawingPage {
        var value = DrawingPage(kind: kind, level: level)
        if let edited = pages.first(where: { $0.id == value.id }) { return edited }
        if kind.levelSpecific && index > 0 { value.number += "-" + String(index + 1) }
        return value
    }
    mutating func save(_ value: DrawingPage) {
        if let i = pages.firstIndex(where: { $0.id == value.id }) { pages[i] = value } else { pages.append(value) }
    }
    func validate() throws {
        try check(
            author.count <= 96 && client.count <= 100 && job.count <= 70 && revision.count <= 32 && issue.count <= 120
                && (0.4...3.0).contains(weight) && pages.count <= 512 && Set(pages.map(\.id)).count == pages.count
                && pages.reduce(0) { $0 + $1.annotations.count } <= 16_384, "Invalid drawing book or title block.")
        try check(
            pages.reduce(0) { $0 + $1.items.reduce(0) { $0 + $1.path.points.count } } <= 65_536,
            "Limit the drawing set to 65,536 takeoff points.")
        for page in pages { try page.validate() }
        if let roomTags {
            try check(
                roomTags.count <= 1024
                    && roomTags.allSatisfy {
                        (1...80).contains($0.name.count) && abs($0.position.x) <= 1e9 && abs($0.position.y) <= 1e9
                    }, "Invalid room label.")
        }
    }
    func set(for project: Project) -> [DrawingPage] {
        guard let levels = project.building?.levels else {
            return [.top, .south, .east, .north, .west, .sectionA, .sectionB].map { page($0, level: nil) }
        }
        var list: [DrawingPage] = []
        let categories = Set(project.features.filter(\.visible).compactMap { $0.component?.category })
        if categories.contains(where: { $0.landscape && $0 != .terrain }) { list.append(page(.site, level: nil)) }
        if categories.contains(.terrain) { list.append(page(.grading, level: nil)) }
        for (index, level) in levels.enumerated()
        where project.features.contains(where: {
            $0.component?.level == level.id && $0.visible && $0.component?.category.landscape == false
        }) {
            list.append(page(.floor, level: level, index: index))
            if categories.contains(where: { $0.interior }) { list.append(page(.interiors, level: level, index: index)) }
            if categories.contains(.ceiling) || project.features.contains(where: { $0.downlight != nil }) {
                list.append(page(.ceiling, level: level, index: index))
            }
        }
        if categories.contains(where: { $0.roof }) { list.append(page(.roof, level: nil)) }
        if categories.contains(where: { !$0.landscape }) {
            for k: DrawingKind in [.south, .east, .north, .west, .sectionA, .sectionB] {
                list.append(page(k, level: nil))
            }
        }
        return list
    }
}
extension Project {
    var sheets: DrawingBook { drawings ?? DrawingBook() }
    var defaultView: DrawingKind {
        if building == nil { return .top }
        if features.contains(where: { $0.visible && $0.component?.category == .wall }) { return .floor }
        if features.contains(where: { $0.visible && $0.grade != nil }) { return .grading }
        if features.contains(where: { $0.visible && $0.component?.category.landscape == true }) { return .site }
        return .floor
    }
}
