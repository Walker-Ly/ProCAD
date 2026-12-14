import Foundation

enum Delimited {
    /// Quote every user-authored field. Neutralize spreadsheet formula prefixes.
    static func text(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = trimmed.first.map { "=+-@".contains($0) } == true ? "'" : ""
        return "\"" + prefix + input.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

struct Collision: Identifiable, Sendable {
    var left: Feature
    var right: Feature
    var volume: Double
    var id: String { "\(left.id)-\(right.id)" }
}
struct Coordination: Sendable {
    let collisions: [Collision]
    let excluded: [String]
    let unresolved: Int
    let checked: Int
    let scope: Int

    init(_ project: Project, scene: KernelScene, token: CancelToken) throws {
        try check(
            project.features.count == scene.bodies.count
                && zip(project.features, scene.bodies).allSatisfy { $0.id == $1.id }, "The model has changed.")
        let mask = project.features.map { UInt8($0.visible ? 1 : 0) }
        var error = PCError()
        let result = withExtendedLifetime((scene, token)) {
            mask.withUnsafeBufferPointer {
                pc_clashes(scene.handle, $0.baseAddress, UInt32($0.count), token.handle, &error)
            }
        }
        guard result.owner != nil else {
            throw CADFailure(
                withUnsafeBytes(of: error.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        defer { pc_clashes_free(result) }
        let features = project.features
        collisions = UnsafeBufferPointer(start: result.pairs, count: Int(result.pairCount)).map { pair in
            Collision(left: features[Int(pair.left)], right: features[Int(pair.right)], volume: pair.volume)
        }
        excluded = UnsafeBufferPointer(start: result.excluded, count: Int(result.excludedCount)).map {
            features[Int($0)].name
        }
        unresolved = Int(result.unresolved)
        checked = Int(result.checked)
        scope = project.visibleCount - excluded.count
    }
    func csv() -> Data {
        var text = "First component,Second component,Overlap mm3,Status\r\n"
        for pair in collisions {
            text += "\(Delimited.text(pair.left.name)),\(Delimited.text(pair.right.name)),\(pair.volume),Overlap\r\n"
        }
        for f in excluded { text += Delimited.text(f) + ",,,Unsupported shape\r\n" }
        if unresolved > 0 { text += ",,,\(unresolved) pairs below resolution\r\n" }
        return Data(text.utf8)
    }
}

struct OpeningRecord: Identifiable, Sendable {
    var id: UUID { aperture.id }
    var mark: String
    var level: String
    var wall: Feature
    var aperture: Aperture
}
struct OpeningSchedule: Sendable {
    var entries: [OpeningRecord] = []
    init(_ project: Project) {
        var doors = 0
        var windows = 0
        for f in project.features where f.visible && f.component?.category == .wall {
            guard let component = f.component else { continue }
            let level = project.building?.levels.first { $0.id == component.level }?.name ?? ""
            for a in component.openings.sorted(by: { $0.start < $1.start }) {
                let mark: String
                if a.kind == .door {
                    doors += 1
                    mark = String(format: "D%02d", doors)
                } else {
                    windows += 1
                    mark = String(format: "W%02d", windows)
                }
                entries.append(OpeningRecord(mark: mark, level: level, wall: f, aperture: a))
            }
        }
    }
    func csv() -> Data {
        var text = "Mark,Type,Level,Wall,Start mm,Width mm,Height mm,Sill mm,Head mm,Rough area m2\r\n"
        for e in entries {
            let a = e.aperture
            let fields = [
                e.mark, a.kind.rawValue, Delimited.text(e.level), Delimited.text(e.wall.name), String(a.start),
                String(a.width), String(a.height), String(a.sill), String(a.sill + a.height),
                String(a.width * a.height / 1e6),
            ]
            text += fields.joined(separator: ",") + "\r\n"
        }
        return Data(text.utf8)
    }
}

enum StockType: String, CaseIterable, Sendable {
    case panel = "Sheet goods"
    case linear = "Linear stock"
}
struct CutSettings: Equatable, Sendable {
    var type = StockType.panel
    var length = 2440.0
    var width = 1220.0
    var kerf = 3.2
    var trim = 6.0
    var rotate = false
}

struct Piece: Identifiable, Sendable {
    let id: PartID
    let number: Int
    let label: String
    let material: String
    let key: String
    let length: Double
    let width: Double
    let thickness: Double
    var area: Double { length * width }
}
struct Cut: Identifiable, Sendable {
    var id: PartID { piece.id }
    let piece: Piece
    let x: Double
    let y: Double
    let rotated: Bool
    var width: Double { rotated ? piece.width : piece.length }
    var height: Double { rotated ? piece.length : piece.width }
}
struct StockLayout: Sendable {
    struct Free: Sendable { var x, y, w, h: Double }
    var length: Double
    var width: Double
    var cuts: [Cut] = []
    var spaces: [Free] = []
    var yield: Double { cuts.reduce(0) { $0 + $1.piece.area } / (length * width) }
    var largestOffcut: Free? { spaces.max { $0.w * $0.h < $1.w * $1.h } }
}

struct CutPlan: Sendable {
    var sheets: [StockLayout] = []
    var oversized: [Piece] = []
    var count: Int { sheets.reduce(0) { $0 + $1.cuts.count } }
    var utilization: Double {
        let area = sheets.reduce(0.0) { $0 + $1.length * $1.width }
        let used = sheets.reduce(0.0) { $0 + $1.yield * $1.length * $1.width }
        return area > 0 ? used / area : 0
    }
    init(project: Project, settings: CutSettings) throws {
        let cfg = settings
        let linear = cfg.type == .linear
        try check(
            [cfg.length, cfg.width, cfg.kerf, cfg.trim].allSatisfy { $0 >= 0 && $0 <= 1e7 }
                && cfg.length > cfg.trim * 2 && (linear || cfg.width > cfg.trim * 2),
            "Stock must have usable dimensions after trimming.")
        var parts: [Piece] = []
        for (index, f) in project.features.enumerated() where f.visible {
            guard let c = f.component?.category else { continue }
            let dims: [Double]
            if linear {
                switch c {
                case .beam, .girder, .joist, .crown, .baseboard: dims = [f.size.x, f.size.y, f.size.z]
                case .column, .stud: dims = [f.size.z, f.size.x, f.size.y]
                default: continue
                }
            } else {
                guard [.cabinet, .counter, .backsplash].contains(c) else { continue }
                dims = [f.size.x, f.size.y, f.size.z].sorted(by: >)
            }
            let spec = [
                c.rawValue, f.finish.name, f.finish.sampleID?.uuidString ?? "", String(describing: f.finish.rgb),
                String(f.finish.pattern?.rawValue ?? 0),
                String(f.finish.metal), String(f.finish.roughness), String(dims[2]), linear ? String(dims[1]) : "",
                c == .girder ? "\(f.parameter)/\(f.shift.x)" : "",
            ].joined(separator: "|")
            let assembly = project.groups.first(where: { $0.id == f.group })?.name
            parts.append(
                Piece(
                    id: f.id, number: index + 1, label: [assembly, f.name].compactMap { $0 }.joined(separator: " / "),
                    material: f.finish.name, key: spec, length: dims[0], width: dims[1], thickness: dims[2]))
        }
        try check(parts.count <= 3000, "Isolate 3,000 or fewer parts per nesting pass.")
        let groups = Dictionary(grouping: parts, by: \.key)
        for key in groups.keys.sorted() {
            try Task.checkCancellation()
            let group = groups[key]!
            var candidates = [Piece]()
            let w = cfg.length - 2 * cfg.trim
            let h = linear ? group[0].width : cfg.width - 2 * cfg.trim
            for p in group {
                if p.length <= w && p.width <= h || (!linear && cfg.rotate && p.width <= w && p.length <= h) {
                    candidates.append(p)
                } else {
                    oversized.append(p)
                }
            }
            if candidates.isEmpty { continue }
            var best: [StockLayout]?
            // Try area, long-edge and short-edge order, with both guillotine
            // split orientations. Prefer fewer blanks, then reusable offcuts.
            for strategy in 0..<(linear ? 1 : 6) {
                let score: (Piece) -> Double = { p in
                    switch strategy / 2 {
                    case 0: p.area
                    case 1: p.length
                    default: p.width
                    }
                }
                let ordered = candidates.sorted { a, b in
                    score(a) == score(b) ? a.number < b.number : score(a) > score(b)
                }
                let layouts = try Self.place(ordered, cfg: cfg, across: strategy % 2 == 0)
                if let current = best {
                    if layouts.count > current.count { continue }
                    if layouts.count == current.count && Self.salvage(layouts) <= Self.salvage(current) { continue }
                }
                best = layouts
            }
            if let best { sheets += best }
        }
        try check(count + oversized.count == parts.count, "Cut list lost a part.")
    }
    private static func salvage(_ layouts: [StockLayout]) -> Double {
        layouts.reduce(0) { value, s in
            guard let offcut = s.largestOffcut else { return value }
            return value + offcut.w * offcut.h
        }
    }
    private static func place(_ parts: [Piece], cfg: CutSettings, across: Bool) throws -> [StockLayout] {
        var stock: [StockLayout] = []
        let linear = cfg.type == .linear
        let blankWidth = linear ? parts[0].width : cfg.width
        let rotate = !linear && cfg.rotate
        let border = linear ? 0 : cfg.trim
        for p in parts {
            try Task.checkCancellation()
            var selected: (sheet: Int, slot: Int, turned: Bool)?
            var best = Double.infinity
            for i in stock.indices {
                for (j, free) in stock[i].spaces.enumerated() {
                    let fits = free.w >= p.length && free.h >= p.width
                    let turned = rotate && free.w >= p.width && free.h >= p.length
                    guard fits || turned else { continue }
                    let cost = free.w * free.h - p.area
                    if cost < best {
                        best = cost
                        let preferTurn =
                            min(free.w - p.width, free.h - p.length) < min(free.w - p.length, free.h - p.width)
                        selected = (i, j, turned && (!fits || preferTurn))
                    }
                }
            }
            if selected == nil {
                let f = StockLayout.Free(
                    x: cfg.trim, y: border, w: cfg.length - cfg.trim * 2, h: blankWidth - border * 2)
                selected = (stock.count, 0, p.length > f.w || p.width > f.h)
                stock.append(StockLayout(length: cfg.length, width: blankWidth, spaces: [f]))
            }
            guard let (i, j, rotated) = selected else { throw CADFailure("Failed to select stock.") }
            let f = stock[i].spaces.remove(at: j)
            let cut = Cut(piece: p, x: f.x, y: f.y, rotated: rotated)
            try check(cut.width <= f.w && cut.height <= f.h, "Part exceeds the selected stock.")
            stock[i].cuts.append(cut)
            let right = f.w - cut.width - cfg.kerf
            let top = f.h - cut.height - cfg.kerf
            if right > 0 {
                stock[i].spaces.append(
                    .init(x: f.x + cut.width + cfg.kerf, y: f.y, w: right, h: across ? cut.height : f.h))
            }
            if top > 0 {
                stock[i].spaces.append(
                    .init(x: f.x, y: f.y + cut.height + cfg.kerf, w: across ? f.w : cut.width, h: top))
            }
        }
        return stock
    }
    func csv() -> Data {
        var text = "Stock,Part,Component,Finish,Length mm,Width mm,Thickness mm,X mm,Y mm,Rotated,Status\r\n"
        for (i, sheet) in sheets.enumerated() {
            for cut in sheet.cuts {
                let p = cut.piece
                text +=
                    "\(i+1),\(p.number),\(Delimited.text(p.label)),\(Delimited.text(p.material)),\(p.length),\(p.width),\(p.thickness),\(cut.x),\(cut.y),\(cut.rotated),Placed\r\n"
            }
        }
        for p in oversized {
            text +=
                ",\(p.number),\(Delimited.text(p.label)),\(Delimited.text(p.material)),\(p.length),\(p.width),\(p.thickness),,,,Oversized\r\n"
        }
        return Data(text.utf8)
    }
}

struct ClearRoom: Identifiable, Sendable {
    let id: Int
    let points: [Point2]
    let area: Double
    let perimeter: Double
    let label: Point2
    var name: String { "Room " + String(id + 1) }
    func floor(level: Level, thickness: Double, finish: Finish) throws -> Feature {
        guard let start = points.first else { throw CADFailure("A room with islands requires more than one contour.") }
        let lo = points.reduce(start) { SIMD2(min($0.x, $1.x), min($0.y, $1.y)) }
        let hi = points.reduce(start) { SIMD2(max($0.x, $1.x), max($0.y, $1.y)) }
        let center = (lo + hi) / 2
        return Feature(
            name: name + " floor", operation: .extrude, size: Point3(hi.x - lo.x, hi.y - lo.y, thickness),
            origin: Point3(center.x, center.y, level.elevation), profile: points.map { $0 - center }, finish: finish,
            component: Component(category: .flooring, level: level.id))
    }
}
struct Enclosures: Sendable {
    let rooms: [ClearRoom]
    let walls: [Feature]
    let level: Level
    init(_ project: Project, scene: KernelScene, level: Level) throws {
        let keep: (Feature) -> Bool = {
            $0.visible && $0.component?.category == .wall && $0.component?.level == level.id
        }
        let mask = project.features.map { UInt8(keep($0) ? 1 : 0) }
        var failure = PCError()
        let output = mask.withUnsafeBufferPointer { pc_rooms(scene.handle, $0.baseAddress, UInt32($0.count), &failure) }
        guard output.owner != nil else {
            throw CADFailure(
                withUnsafeBytes(of: failure.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        defer { pc_rooms_free(output) }
        rooms = UnsafeBufferPointer(start: output.views, count: output.count).enumerated().map { i, r in
            let points = UnsafeBufferPointer(start: r.points, count: r.count).map(\.value)
            return ClearRoom(id: i, points: points, area: r.area, perimeter: r.perimeter, label: r.center.value)
        }
        walls = project.features.filter(keep)
        self.level = level
    }
    func csv() -> Data {
        var text = "Level,Room,Net area m2,Net area ft2,Inside perimeter m,Inside perimeter ft,Single contour\r\n"
        for r in rooms {
            text +=
                "\(Delimited.text(level.name)),\(r.name),\(r.area/1e6),\(r.area/Basis.area.factor(.imperial)),\(r.perimeter/1000),\(r.perimeter/304.8),\(!r.points.isEmpty)\r\n"
        }
        return Data(text.utf8)
    }
}
