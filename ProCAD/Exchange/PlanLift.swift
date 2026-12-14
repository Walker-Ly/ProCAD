import CoreGraphics
import Foundation
import ImageIO
import simd

struct PlanSegment: Identifiable, Sendable, Equatable {
    var id = UUID()
    var a: Point2
    var b: Point2
    var layer = "Walls"
    var length: Double { simd_distance(a, b) }
}

struct PlanDrawing: Sendable {
    var name: String
    var segments: [PlanSegment]
    var minimum: Point2
    var maximum: Point2
    var mmPerUnit: Double?
    var notices: [String] = []
    var image: CGImage?
    var page = 1
    var pages = 1
    var sourceURL: URL?
    var layers: [String] { Array(Set(segments.map(\.layer))).sorted() }
    var preferredLayer: String? { layers.first { $0.lowercased().contains("wall") } }
    var span: Point2 { maximum - minimum }

    static func read(url: URL, page: Int = 1) throws -> PlanDrawing {
        let data = try Folio.read(url)
        let name = String(url.deletingPathExtension().lastPathComponent.prefix(120))
        switch url.pathExtension.lowercased() {
        case "dxf": return try DXF.decode(data, name: name)
        case "pdf":
            guard let provider = CGDataProvider(data: data as CFData),
                let pdf = CGPDFDocument(provider), pdf.isUnlocked, let sheet = pdf.page(at: page)
            else {
                throw CADFailure("Cannot open this PDF page. Check the file and password protection.")
            }
            let box = sheet.getBoxRect(.cropBox)
            let rotated = sheet.rotationAngle % 180 != 0
            let w = rotated ? box.height : box.width
            let h = rotated ? box.width : box.height
            try check(w.isFinite && h.isFinite && w >= 1 && h >= 1, "Invalid PDF page bounds.")
            let scale = 2048 / max(w, h)
            let context = try canvas(width: Int((w * scale).rounded()), height: Int((h * scale).rounded()))
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            context.scaleBy(x: CGFloat(context.width) / w, y: CGFloat(context.height) / h)
            context.concatenate(sheet.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(sheet)
            return try raster(context, name: name, page: page, pages: pdf.numberOfPages)
        default:
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
            else {
                throw CADFailure("Choose an ASCII DXF, PDF, PNG or JPEG construction plan.")
            }
            let ctx = try canvas(width: image.width, height: image.height)
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return try raster(ctx, name: name, page: 1, pages: 1)
        }
    }

    private static func canvas(width: Int, height: Int) throws -> CGContext {
        guard width >= 8, height >= 8, width <= 2048, height <= 2048,
            let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw CADFailure("Unsupported plan aspect ratio or size.") }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx
    }

    private static func raster(_ ctx: CGContext, name: String, page: Int, pages: Int) throws -> PlanDrawing {
        guard let image = ctx.makeImage(), let data = ctx.data else { throw CADFailure("Plan rasterization failed.") }
        let found = try WallScan.plan(
            UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: ctx.width * ctx.height),
            width: ctx.width, height: ctx.height)
        return PlanDrawing(
            name: name, segments: found, minimum: .zero, maximum: Point2(Double(ctx.width), Double(ctx.height)),
            mmPerUnit: nil,
            notices: [
                "Horizontal and vertical strokes are suggestions. Remove annotations, trace missed walls and calibrate before building."
            ],
            image: image, page: page, pages: pages)
    }

    func model(
        from lines: [PlanSegment], scale: Double, height: Double, thickness: Double, slab: Bool,
        floorFinish: Finish = .oakBoards, options: Bool = false, keepReference: Bool = false,
        doors: Set<DoorGap.ID> = [], openingHeight: Double = 2100
    ) throws
        -> Project
    {
        try check((1...4096).contains(lines.count), "Accept between 1 and 4,096 wall segments.")
        try check(
            scale.isFinite && scale > 0 && (0.01...1e6).contains(height) && (0.01...1e5).contains(thickness),
            "Use a positive scale, height and thickness in millimeters.")
        var lo = lines[0].a
        var hi = lo
        for s in lines {
            try check(
                s.a.x.isFinite && s.a.y.isFinite && s.b.x.isFinite && s.b.y.isFinite && s.length * scale >= 0.01,
                "Remove zero-length or unresolved plan segments.")
            lo = simd_min(lo, simd_min(s.a, s.b))
            hi = simd_max(hi, simd_max(s.a, s.b))
        }
        let center = (lo + hi) * 0.5
        let walls = Assembly(name: "Walls")
        let floor = Assembly(name: "Foundation")
        let building = Building()
        let base = building.levels[0].id
        var project = Project(name: name, groups: slab ? [walls, floor] : [walls], building: building)
        if keepReference {
            project.tracing = try makeReference(scale: scale, center: center, level: base)
            project.drawings = referenceBook(level: building.levels[0])
        }
        let runs = try DoorGap.runs(lines, approved: doors, scale: scale, door: openingHeight, height: height)
        for (i, run) in runs.enumerated() {
            let s = run.line
            let v = s.b - s.a
            let midpoint = ((s.a - center) + (s.b - center)) * (0.5 * scale)
            let angle = atan2(v.y, v.x) * 180 / .pi
            let f = Feature(
                name: "Wall \(i+1)", operation: .wall, size: Point3(s.length * scale, thickness, height),
                origin: Point3(midpoint.x, midpoint.y, 0), rotation: angle, group: walls.id, finish: .plaster,
                component: Component(category: .wall, level: base, openings: run.openings))
            project.features.append(f)
        }
        if slab {
            let span = (hi - lo) * scale + Point2(repeating: thickness)
            project.features.append(
                Feature(
                    name: "Floor slab", operation: .block, size: Point3(span.x, span.y, 150),
                    origin: Point3(0, 0, -150), group: floor.id, finish: floorFinish,
                    component: Component(category: .slab, level: base)))
        }
        if options {
            project.looks = [
                Look("As imported", project: project),
                Look("Parquet & sage", project: project.styled([.slab: .parquet, .wall: .sage])),
                Look("Tile & linen", project: project.styled([.slab: .squareTile, .wall: .cream])),
            ]
        }
        try project.validate()
        return project
    }
    func referenceModel(scale: Double) throws -> Project {
        let building = Building()
        let l = building.levels[0]
        var project = Project(name: name, building: building)
        project.tracing = try makeReference(scale: scale, center: (minimum + maximum) * 0.5, level: l.id)
        project.drawings = referenceBook(level: l)
        try project.validate()
        return project
    }
    private func referenceBook(level: Level) -> DrawingBook {
        var book = DrawingBook()
        var page = DrawingPage(kind: .floor, level: level)
        page.hidden.removeAll { $0 == .underlay }
        book.save(page)
        return book
    }
    private func makeReference(scale: Double, center: Point2, level: PartID) throws -> Tracing {
        try check(scale > 0 && scale.isFinite, "Calibrate this drawing before embedding the reference.")
        var pixels = Data()
        var lines: [Tracing.Segment] = []
        if let image {
            let w = image.width
            let h = image.height
            try check((8...2048).contains(w) && (8...2048).contains(h), "Invalid image dimensions.")
            pixels = Data(count: w * h)
            try pixels.withUnsafeMutableBytes { p in
                guard
                    let ctx = CGContext(
                        data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
                else { throw CADFailure("Cannot store a drawing reference.") }
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            }
        } else {
            lines = segments.map { Tracing.Segment(a: ($0.a - center) * scale, b: ($0.b - center) * scale) }
        }
        let value = Tracing(
            level: level, name: name, page: page, lower: (minimum - center) * scale, upper: (maximum - center) * scale,
            segments: lines, width: image?.width ?? 0, height: image?.height ?? 0, grayscale: pixels)
        try value.validate()
        return value
    }
}

/// Long contiguous dark runs are merged across adjacent scanlines. This is
/// a suggestion generator for review. It never guesses a drawing scale.
enum WallScan {
    // Estimate foreground polarity and intensity from the actual scan.
    // Keep the original pixels unchanged for the registered reference.
    static func plan(_ pixels: UnsafeBufferPointer<UInt8>, width: Int, height: Int) throws -> [PlanSegment] {
        try check((8...2048).contains(width) && (8...2048).contains(height) && pixels.count == width * height,
                  "Invalid scan buffer.")
        var histogram = [Int](repeating: 0, count: 256)
        for value in pixels { histogram[Int(value)] += 1 }
        let total = histogram.enumerated().reduce(0.0) { $0 + Double($1.offset * $1.element) }
        var n = 0
        var sum = 0.0
        var best = 0.0
        var split = 0
        var inverted = false
        for i in 0..<255 {
            n += histogram[i]
            sum += Double(i * histogram[i])
            let other = pixels.count - n
            guard n > 0, other > 0 else { continue }
            let gap = (total - sum) / Double(other) - sum / Double(n)
            let score = Double(n) * Double(other) * gap * gap
            if gap >= 12 && score > best {
                best = score
                split = i
                inverted = n > other
            }
        }
        guard best > 0 else { return [] }
        if inverted {
            return try pixels.map { 255 - $0 }.withUnsafeBufferPointer {
                try detect($0, width: width, height: height, threshold: UInt8(255 - split))
            }
        }
        return try detect(pixels, width: width, height: height, threshold: UInt8(split + 1))
    }

    static func detect(_ pixels: UnsafeBufferPointer<UInt8>, width: Int, height: Int, threshold: UInt8 = 145) throws
        -> [PlanSegment]
    {
        try check(
            (8...2048).contains(width) && (8...2048).contains(height) && pixels.count == width * height,
            "Invalid scan buffer.")
        try Task.checkCancellation()
        var failure = PCError()
        let result = pc_scan(pixels.baseAddress, UInt32(width), UInt32(height), threshold, &failure)
        defer { pc_scan_free(result) }
        guard let start = result.segments else {
            throw CADFailure(
                withUnsafeBytes(of: failure.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        try Task.checkCancellation()
        return UnsafeBufferPointer(start: start, count: result.count).map {
            PlanSegment(a: Point2($0.ax, $0.ay), b: Point2($0.bx, $0.by))
        }
    }
}

/// Portico. Suggestions never change walls without explicit approval.
/// Only exact, collinear, nonoverlapping, same-layer runs are candidates.
struct DoorGap: Sendable, Identifiable, Equatable {
    struct ID: Hashable, Sendable {
        let earlier: UUID
        let later: UUID
    }
    let id: ID
    let a, b: Point2
    let width: Double
    let axis: Int
    private struct Track: Hashable {
        let axis: Int
        let coordinate: Double
        let layer: String
    }
    struct Run: Sendable {
        let line: PlanSegment
        let openings: [Aperture]
    }
    static func suggestions(_ lines: [PlanSegment], scale: Double) -> [DoorGap] {
        guard scale > 0 && scale.isFinite && lines.count <= 4096 else { return [] }
        var tracks = [Track: [PlanSegment]]()
        for f in lines where f.length > 0 {
            let axis = f.a.x == f.b.x ? 1 : 0
            let j = 1 - axis
            guard f.a[j] == f.b[j] else { continue }
            let key = Track(axis: axis, coordinate: f.a[j], layer: f.layer)
            tracks[key, default: []].append(f)
        }
        var candidates = [DoorGap]()
        for (line, members) in tracks where members.count > 1 {
            let i = line.axis
            let j = 1 - i
            let ordered = members.sorted { min($0.a[i], $0.b[i]) < min($1.a[i], $1.b[i]) }
            var extent = -Double.infinity
            for (left, right) in zip(ordered, ordered.dropFirst()) {
                if Task.isCancelled { return [] }
                let after = max(left.a[i], left.b[i])
                let before = min(right.a[i], right.b[i])
                let unique = extent <= min(left.a[i], left.b[i])
                extent = max(extent, after)
                let width = (before - after) * scale
                guard unique, extent == after, (600...1800).contains(width) else { continue }
                let crosses = lines.contains { f in
                    if f.id == left.id || f.id == right.id { return false }
                    if min(f.a[j], f.b[j]) > line.coordinate || max(f.a[j], f.b[j]) < line.coordinate { return false }
                    if f.a[j] == f.b[j] { return max(f.a[i], f.b[i]) > after && min(f.a[i], f.b[i]) < before }
                    let t = (line.coordinate - f.a[j]) / (f.b[j] - f.a[j])
                    let x = f.a[i] + t * (f.b[i] - f.a[i])
                    return x >= after && x <= before
                }
                if crosses { continue }
                let a = left.a[i] > left.b[i] ? left.a : left.b
                let b = right.a[i] < right.b[i] ? right.a : right.b
                candidates.append(DoorGap(id: ID(earlier: left.id, later: right.id), a: a, b: b, width: width, axis: i))
            }
        }
        return candidates.sorted { ($0.a.y, $0.a.x, $0.axis) < ($1.a.y, $1.a.x, $1.axis) }
    }

    static func runs(_ lines: [PlanSegment], approved: Set<ID>, scale: Double, door: Double, height: Double) throws
        -> [Run]
    {
        if approved.isEmpty { return lines.map { Run(line: $0, openings: []) } }
        try check(door > 0 && door < height, "The door height must be positive and below the top of the wall.")
        try check(Set(lines.map(\.id)).count == lines.count, "Duplicate wall identifiers.")
        let valid = suggestions(lines, scale: scale).filter { approved.contains($0.id) }
        try check(valid.count == approved.count, "The plan changed. Review the door gaps again.")
        let lookup = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0) })
        let gaps = Dictionary(uniqueKeysWithValues: valid.map { ($0.id.earlier, $0) })
        let followers = Set(valid.map { $0.id.later })
        var result = [Run]()
        for source in lines where !followers.contains(source.id) {
            guard let first = gaps[source.id] else {
                result.append(Run(line: source, openings: []))
                continue
            }
            let axis = first.axis
            let start = source.a[axis] < source.b[axis] ? source.a : source.b
            var current = source
            var doors = [Aperture]()
            while let g = gaps[current.id], let next = lookup[g.id.later] {
                try check(doors.count < 64, "Use at most 64 connected gaps on a single wall.")
                doors.append(
                    Aperture(
                        kind: .door, start: (g.a[axis] - start[axis]) * scale, width: g.width, height: door, sill: 0))
                current = next
            }
            let end = current.a[axis] > current.b[axis] ? current.a : current.b
            result.append(Run(line: PlanSegment(a: start, b: end, layer: source.layer), openings: doors))
        }
        try check(result.count == lines.count - approved.count, "A door sequence could not be resolved.")
        return result
    }
}
