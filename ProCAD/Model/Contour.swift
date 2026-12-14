import Foundation
import simd

struct GradeGrid: Codable, Equatable, Sendable {
    var columns = 5
    var rows = 5
    /// Existing and proposed elevations relative to the terrain origin.
    var elevations = [Point2](repeating: .zero, count: 25)
    var interval = 200.0
    var proposed = true

    func validate() throws {
        try check(
            (2...41).contains(columns) && (2...41).contains(rows) && elevations.count == columns * rows,
            "A complete grid with 2–41 stations along each side is required.")
        try check(
            (0.01...1e9).contains(interval) && elevations.allSatisfy { abs($0.x) <= 1e9 && abs($0.y) <= 1e9 },
            "Check the spot elevations and contour interval.")
    }
    func position(_ index: Int) -> Point2 {
        Point2(Double(index % columns) / Double(columns - 1), Double(index / columns) / Double(rows - 1))
    }
    func point(_ index: Int, in feature: Feature) -> Point2 {
        let local = (position(index) - 0.5) * Point2(feature.size.x, feature.size.y)
        let u = feature.direction
        return feature.xy + u * local.x + Point2(-u.y, u.x) * local.y
    }
    func height(_ index: Int) -> Double { proposed ? elevations[index].y : elevations[index].x }
    /// Interpolate on the same SW to NE split used by ProCore.
    func interpolate(at uv: Point2) -> Point2 {
        let p = simd_clamp(uv, Point2.zero, Point2(repeating: 1)) * Point2(Double(columns - 1), Double(rows - 1))
        let i = min(columns - 2, Int(p.x))
        let j = min(rows - 2, Int(p.y))
        let k = j * columns + i
        let u = p.x - Double(i)
        let v = p.y - Double(j)
        let a = elevations[k]
        let b = elevations[k + 1]
        let c = elevations[k + columns + 1]
        let d = elevations[k + columns]
        if v <= u { return (1 - u) * a + (u - v) * b + v * c }
        return (1 - v) * a + u * c + (v - u) * d
    }
    func resampled(columns: Int, rows: Int) throws -> Self {
        try validate()
        try check((2...41).contains(columns) && (2...41).contains(rows), "Use 2–41 stations per side.")
        var new = self
        new.columns = columns
        new.rows = rows
        new.elevations = (0..<(columns * rows)).map { interpolate(at: new.position($0)) }
        return new
    }
    mutating func applyPlane(base: Double, xPercent: Double, yPercent: Double, size: Point3) {
        for i in elevations.indices {
            let uv = position(i)
            let z = base + (uv.x * size.x * xPercent + uv.y * size.y * yPercent) / 100
            if proposed { elevations[i].y = z } else { elevations[i].x = z }
        }
    }
    static func read(_ data: Data, level: Level) throws -> Feature {
        try check(data.count <= 2 * 1024 * 1024, "Survey CSV exceeds 2 MB.")
        guard var text = String(data: data, encoding: .utf8) else { throw CADFailure("Use a UTF-8 survey CSV.") }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        let lines = text.split(whereSeparator: \.isNewline)
        func cells(_ row: Substring) -> [String] {
            row.split(separator: ",", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
        }
        let required = ["x_mm", "y_mm", "existing_mm"]
        guard let start = lines.first else { throw CADFailure("Survey CSV is empty.") }
        let header = cells(start).map { $0.lowercased() }
        try check(
            header == required || header == required + ["proposed_mm"],
            "Use the header x_mm,y_mm,existing_mm with optional fourth column proposed_mm.")
        try check((5...1682).contains(lines.count), "Supply a complete 2 × 2 to 41 × 41 station grid.")
        var stations = [Point2: Point2]()
        var xs = Set<Double>()
        var ys = Set<Double>()
        for (i, row) in lines.dropFirst().enumerated() {
            let numbers = cells(row)
            let values = numbers.compactMap(Double.init)
            try check(
                numbers.count == header.count && values.count == header.count && values.allSatisfy { abs($0) <= 1e9 },
                "Invalid station on survey line \(i+2).")
            let xy = Point2(values[0], values[1])
            try check(stations[xy] == nil, "Duplicate survey position on line \(i+2).")
            xs.insert(xy.x)
            ys.insert(xy.y)
            stations[xy] = Point2(values[2], values.last!) - level.elevation
        }
        let x = xs.sorted()
        let y = ys.sorted()
        try check(
            (2...41).contains(x.count) && (2...41).contains(y.count) && x.count * y.count == stations.count,
            "Use a full rectangular XY grid with no missing positions, 2–41 stations on each side.")
        for axis in [x, y] {
            let stride = (axis.last! - axis[0]) / Double(axis.count - 1)
            try check(
                axis.enumerated().allSatisfy { i, value in
                    abs(value - (axis[0] + Double(i) * stride)) <= max(1e-7, abs(value) * 64 * Double.ulpOfOne)
                }, "Survey spacing must be uniform along each axis.")
        }
        var f = Feature.part(.terrain, level: level)
        f.origin = Point3((x[0] + x.last!) / 2, (y[0] + y.last!) / 2, level.elevation)
        f.size = Point3(x.last! - x[0], y.last! - y[0], 1000)
        var elevations = [Point2]()
        for v in y { for u in x { elevations.append(stations[Point2(u, v)]!) } }
        f.grade = GradeGrid(
            columns: x.count, rows: y.count, elevations: elevations, interval: 200, proposed: header.count == 4)
        try f.grade?.validate()
        return f
    }
    func csv(_ feature: Feature) -> Data {
        var text = "x_mm,y_mm,existing_mm,proposed_mm\r\n"
        for i in elevations.indices {
            let xy = point(i, in: feature)
            let z = elevations[i] + feature.origin.z
            text += "\(xy.x),\(xy.y),\(z.x),\(z.y)\r\n"
        }
        return Data(text.utf8)
    }
}

struct GradeStudy: Sendable {
    struct Line: Sendable {
        let a, b: Point2
        let height: Double
    }
    let cut, fill, area, footprint, low, high, maximumGrade: Double
    let contours: [Line]
    var net: Double { fill - cut }
    init(_ scene: KernelScene, terrain: Feature, token: CancelToken) throws {
        guard let grid = terrain.grade, let i = scene.bodies.firstIndex(where: { $0.id == terrain.id }) else {
            throw CADFailure("Select a valid terrain grid.")
        }
        var error = PCError()
        let result = withExtendedLifetime((scene, token)) {
            pc_grade(scene.handle, UInt32(i), grid.interval, token.handle, &error)
        }
        guard result.owner != nil else {
            if Task.isCancelled { throw CancellationError() }
            throw CADFailure(
                withUnsafeBytes(of: error.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        defer { pc_grade_free(result) }
        let m = result.stats
        cut = m.cut
        fill = m.fill
        low = m.low
        high = m.high
        area = m.area
        footprint = m.footprint
        maximumGrade = m.maximumGrade
        contours = UnsafeBufferPointer(start: result.contours, count: result.count).map {
            Line(a: $0.a.value, b: $0.b.value, height: $0.elevation)
        }
    }
    func report(_ units: DrawingUnits) -> Data {
        let v = Basis.volume.factor(units)
        let a = Basis.area.factor(units)
        let vol = Basis.volume.symbol(units)
        let areaUnit = Basis.area.symbol(units)
        let rows: [(String, Double, String)] = [
            ("Cut", cut / v, vol), ("Fill", fill / v, vol), ("Fill minus cut", net / v, vol),
            ("Plan area", footprint / a, areaUnit),
            ("Surface area", area / a, areaUnit), ("Low elevation", low, "mm"), ("High elevation", high, "mm"),
            ("Steepest triangle", maximumGrade * 100, "%"),
        ]
        let header = "Grade study,Quantity,Unit\r\n"
        return Data(
            (header + rows.map { "\($0.0),\($0.1),\($0.2)\r\n" }.joined()
                + "Geometric volumes only. No bulking or compaction factor.\r\n").utf8)
    }
}

extension Project {
    static func hillside() throws -> Project {
        let level = Level(name: "Site datum", elevation: 0)
        var grade = GradeGrid()
        grade.columns = 7
        grade.rows = 5
        grade.elevations = (0..<35).map { i in
            let p = grade.position(i)
            let z = (p.x * 610 + p.y * 1530 + 310 * sin(p.y * 5.3 + p.x * 4.1)).rounded()
            let pad = (500 + p.x * 290 + p.y * 800).rounded()
            return Point2(z, pad)
        }
        var terrain = Feature.part(.terrain, level: level)
        terrain.name = "Terrace grading"
        terrain.grade = grade
        terrain.size = Point3(24000, 16000, 1200)
        var p = Project(name: "Hillside terrace", building: Building(levels: [level], units: .metric))
        p.put(terrain)
        try p.validate()
        return p
    }
}

extension Feature {
    func elevation(at point: Point2) -> Double? {
        guard let grid = grade, size.x > 0, size.y > 0 else { return nil }
        let p = point - xy
        let u = direction
        let v = Point2(-u.y, u.x)
        let uv = Point2(dot(p, u) / size.x, dot(p, v) / size.y) + 0.5
        guard min(uv.x, uv.y) >= -1e-12, max(uv.x, uv.y) <= 1 + 1e-12 else { return nil }
        let z = grid.interpolate(at: uv)
        return origin.z + (grid.proposed ? z.y : z.x)
    }
}

extension Project {
    func ground(at point: Point2, on level: PartID) -> Double? {
        features.compactMap { f -> Double? in
            guard f.grade != nil && f.visible && f.levelID == level else { return nil }
            return f.elevation(at: point)
        }.max()
    }
    @discardableResult mutating func placeOnGrade(_ terrain: Feature) -> Int {
        var count = 0
        for i in features.indices
        where features[i].levelID == terrain.levelID && features[i].component?.category.plant == true {
            if let z = terrain.elevation(at: features[i].xy) {
                features[i].origin.z = z
                count += 1
            }
        }
        return count
    }
}
