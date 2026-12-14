import CoreGraphics
import Foundation
import simd

/// Owns the output arena. Paths and vertices are immutable borrows into it.
/// A drawing can outlive its scene. No kernel pointer escapes deinit.
final class Linework: @unchecked Sendable {
    private let data: PCDrawing
    var paths: UnsafeBufferPointer<PCPath> { UnsafeBufferPointer(start: data.paths, count: Int(data.pathCount)) }
    var points: UnsafeBufferPointer<PCPoint> { UnsafeBufferPointer(start: data.points, count: Int(data.pointCount)) }
    var curved: Int { Int(data.curved) }
    let layers: [SheetLayer]
    let plants: [Feature]
    let grades: [(feature: Feature, study: GradeStudy)]
    let openings: [OpeningRecord]
    let rooms: [ClearRoom]
    let roomWarning: String?
    let pins: [DraftPin]
    let lo, hi: Point2
    let wallBounds: (lo: Point2, hi: Point2)?
    let units: DrawingUnits
    let count: Int
    let level: Level?
    let catalog: [Feature]
    let materials: SheetMaterials
    let showsReference: Bool
    func vertices(_ path: PCPath) -> Slice<UnsafeBufferPointer<PCPoint>> {
        points[Int(path.first)..<Int(path.first + path.count)]
    }

    init(project: Project, scene: KernelScene, page: DrawingPage, token: CancelToken) throws {
        try page.validate()
        try check(
            project.features.count == scene.bodies.count
                && zip(project.features, scene.bodies).allSatisfy { $0.id == $1.id },
            "The model changed during drawing generation.")
        let level = project.building?.levels.first(where: { $0.id == page.levelID })
        self.level = level
        catalog = project.features
        materials = SheetMaterials(project: project)
        units = project.units
        let plan = page.kind
        let hides = Set(page.hidden)
        let showSource =
            plan.plan && !hides.contains(.underlay) && project.tracing != nil
            && (level == nil || project.tracing?.level == level?.id)
        showsReference = showSource
        let limit = page.limit(in: project)
        let maskLayers = project.features.map { f in
            if f.component?.category == .deck && (plan == .floor || plan == .interiors) { return SheetLayer.floors }
            return SheetLayer(f)
        }
        layers = maskLayers
        var plants: [Feature] = []
        var surveys = [(Feature, GradeStudy)]()
        var pins: [DraftPin] = []
        if showSource, let tracing = project.tracing {
            for segment in tracing.segments {
                pins.append(DraftPin(segment.a))
                pins.append(DraftPin(segment.b))
            }
        }
        var visible = Set<PartID>()
        var mask = [UInt8](repeating: 0, count: project.features.count)
        var low = Point2(repeating: Double.infinity)
        var high = -low
        var wallLow = low
        var wallHigh = high
        let floorProjection = plan == .floor || plan == .interiors
        let ceiling = plan == .ceiling
        // Furniture auxiliaries inherit the level of their scheduled assembly.
        let fixtureGroups = Set(project.features.filter { $0.component?.category == .furniture }.compactMap(\.group))
        for (i, f) in project.features.enumerated() {
            let layer = maskLayers[i]
            if page.visibleOnly && !f.visible || hides.contains(layer) { continue }
            if let l = level, let id = f.levelID, id != l.id { continue }
            if let group = f.group, fixtureGroups.contains(group), hides.contains(.interiors) { continue }
            if floorProjection && f.origin.z > limit && f.operation.isBlockFamily { continue }
            if ceiling && f.component?.category.roof == true { continue }
            if plan == .grading || plan == .site, let grid = f.grade {
                let survey = try GradeStudy(scene, terrain: f, token: token)
                try check(
                    surveys.reduce(0) { $0 + $1.1.contours.count } + survey.contours.count <= 120_000,
                    "Too many contour lines on one sheet. Increase the contour interval.")
                surveys.append((f, survey))
                for j in grid.elevations.indices { pins.append(DraftPin(grid.point(j, in: f))) }
            }
            if (plan == .site || floorProjection) && f.component?.category.plant == true {
                plants.append(f)
                let radius = Point2(repeating: f.size.x / 2)
                low = simd_min(low, f.xy - radius)
                high = simd_max(high, f.xy + radius)
                pins.append(DraftPin(f.xy, body: f.id, reference: .center))
                continue
            }
            visible.insert(f.id)
            mask[i] = 1
            if floorProjection && f.operation == .wall && f.origin.z < limit {
                for point in f.footprint() {
                    wallLow = simd_min(wallLow, point)
                    wallHigh = simd_max(wallHigh, point)
                }
            }
            if plan.plan && f.component != nil && f.operation != .extrude {
                pins.append(DraftPin(f.xy, body: f.id, reference: .center))
                if f.component?.category.plant == true { continue }
                if f.operation == .wall {
                    pins.append(DraftPin(f.start, body: f.id, reference: .start))
                    pins.append(DraftPin(f.end, body: f.id, reference: .end))
                    for o in f.component?.openings ?? [] {
                        let start = f.start + f.direction * o.start
                        pins.append(DraftPin(start, body: f.id, reference: .openingStart, opening: o.id))
                        pins.append(
                            DraftPin(start + f.direction * o.width, body: f.id, reference: .openingEnd, opening: o.id))
                    }
                }
                for (j, v) in f.footprint().enumerated() {
                    pins.append(DraftPin(v, body: f.id, reference: .corner, corner: j))
                }
            }
        }
        self.plants = plants
        wallBounds = wallLow.x.isFinite ? (wallLow, wallHigh) : nil
        grades = surveys
        count = visible.count + plants.count
        var scheduled = project
        if !page.visibleOnly { for i in scheduled.features.indices { scheduled.features[i].visible = true } }
        let schedule = OpeningSchedule(scheduled)
        openings = schedule.entries.filter { e in
            let h = limit - e.wall.origin.z
            // Section geometry samples the retained side just below the plane.
            return floorProjection && visible.contains(e.wall.id) && h > e.aperture.sill
                && h <= e.aperture.sill + e.aperture.height
        }
        if let level, floorProjection, !hides.contains(.walls) {
            do {
                let enclosure = try Enclosures(scheduled, scene: scene, level: level)
                rooms = enclosure.rooms
                roomWarning = nil
            } catch {
                rooms = []
                roomWarning = error.localizedDescription
            }
        } else {
            rooms = []
            roomWarning = nil
        }
        var failure = PCError()
        let output = withExtendedLifetime((scene, token)) {
            mask.withUnsafeBufferPointer {
                pc_project(scene.handle, $0.baseAddress, UInt32($0.count), plan.side, limit, token.handle, &failure)
            }
        }
        guard output.owner != nil else {
            if Task.isCancelled { throw CancellationError() }
            throw CADFailure(
                withUnsafeBytes(of: failure.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        data = output
        let flip = ceiling
        let array = UnsafeBufferPointer(start: output.points, count: Int(output.pointCount))
        for p in array {
            let q = flip ? Point2(p.x, -p.y) : p.value
            low = simd_min(low, q)
            high = simd_max(high, q)
        }
        // Physical-edge endpoints are valid static snap targets for arbitrary
        // geometry. Typed references above take priority on coincident snaps.
        for path in UnsafeBufferPointer(start: output.paths, count: Int(output.pathCount))
        where path.kind == 1 || path.kind == 3 {
            if pins.count >= 100_000 { break }
            let start = Int(path.first)
            for j in start..<(start + 2) {
                let p = array[j]
                pins.append(DraftPin(flip ? Point2(p.x, -p.y) : p.value))
            }
        }
        self.pins = pins
        if !low.x.isFinite {
            if showSource, let t = project.tracing {
                low = t.lower
                high = t.upper
            } else {
                low = Point2(-4400, -2900)
                high = Point2(4400, 2900)
            }
        }
        lo = low
        hi = high
    }
    deinit { pc_project_free(data) }

    func snap(_ p: Point2, distance: Double, grid: Double) -> DraftPin {
        var target = DraftPin(grid > 0 ? (p / grid).rounded(.toNearestOrAwayFromZero) * grid : p)
        var best = distance * distance
        for pin in pins {
            let d = simd_distance_squared(p, pin.position)
            if d < best {
                target = pin
                best = d
                if d == 0 { break }
            }
        }
        return target
    }
}

struct PaperLayout: Sendable {
    let page: CGRect
    let frame: CGRect
    let panel: CGRect
    let drawing: CGRect
    let denominator: Double
    let center: Point2
    let fits: Bool
    let units: DrawingUnits
    var ratio: Double { 72 / (25.4 * denominator) }
    static func scales(_ units: DrawingUnits) -> [Double] {
        units == .metric
            ? [0.5, 1, 2, 5, 10, 15, 20, 25, 30, 40, 50, 60, 75, 100, 125, 150, 200, 250, 500, 1000]
            : [0.5, 1, 2, 4, 8, 12, 16, 24, 32, 48, 64, 96, 128, 192, 384, 768]
    }
    static func label(_ value: Double, units: DrawingUnits) -> String {
        if value == 0 { return "Fit to sheet" }
        if units == .imperial {
            switch value {
            case 12: return "1″ = 1′"
            case 16: return "3/4″ = 1′"
            case 24: return "1/2″ = 1′"
            case 32: return "3/8″ = 1′"
            case 48: return "1/4″ = 1′"
            case 64: return "3/16″ = 1′"
            case 96: return "1/8″ = 1′"
            case 128: return "3/32″ = 1′"
            case 192: return "1/16″ = 1′"
            default: break
            }
        }
        if value < 1 { return (1 / value).display(2) + ":1" }
        return "1:" + value.display(2)
    }
    var label: String { Self.label(denominator, units: units) }
    init(board size: CGSize, center: Point2, denominator: Double, units: DrawingUnits) {
        self.page = CGRect(origin: .zero, size: size)
        self.frame = page
        self.panel = .zero
        self.drawing = page
        self.units = units
        self.center = center
        self.denominator = denominator
        self.fits = true
    }
    init(book: DrawingBook, sheet: DrawingPage, model: Linework, project: Project) {
        page = CGRect(origin: .zero, size: book.paper.size)
        frame = page.insetBy(dx: 24, dy: 24)
        let width = max(201, min(256, frame.width * 0.17))
        panel = CGRect(x: frame.maxX - width, y: frame.minY, width: width, height: frame.height)
        drawing = CGRect(
            x: frame.minX + 12, y: frame.minY + 54, width: frame.width - panel.width - 24, height: frame.height - 108)
        units = project.units
        var lo = model.lo
        var hi = model.hi
        if model.showsReference, let tracing = project.tracing {
            lo = simd_min(lo, tracing.lower)
            hi = simd_max(hi, tracing.upper)
        }
        if sheet.showsTally {
            for item in sheet.items {
                for p in item.path.points {
                    lo = simd_min(lo, p)
                    hi = simd_max(hi, p)
                }
            }
        }
        if !sheet.hidden.contains(.marks) {
            for mark in sheet.annotations {
                let (a, b, _) = mark.points(project)
                if mark.kind == .circle {
                    let r = Point2(repeating: simd_distance(a, b))
                    lo = simd_min(lo, a - r)
                    hi = simd_max(hi, a + r)
                } else {
                    lo = simd_min(lo, simd_min(a, b))
                    hi = simd_max(hi, simd_max(a, b))
                }
            }
        }
        center = (lo + hi) * 0.5
        let available = drawing.insetBy(dx: 59, dy: 58)
        let required = max((hi.x - lo.x) / available.width, (hi.y - lo.y) / available.height) * 72 / 25.4
        let auto = Self.scales(project.units).first(where: { $0 >= required }) ?? max(1, ceil(required))
        denominator = sheet.scale > 0 ? sheet.scale : auto
        fits = denominator + 1e-10 >= required
    }
    func paper(_ v: Point2) -> CGPoint {
        let p = (v - center) * ratio
        return CGPoint(x: drawing.midX + p.x, y: drawing.midY + p.y)
    }
    func world(_ v: CGPoint) -> Point2 { center + Point2(v.x - drawing.midX, v.y - drawing.midY) / ratio }
}
