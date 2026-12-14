import CoreGraphics
import Foundation
import ImageIO
import simd

@discardableResult
func planTests() throws -> [Project] {
    let url = URL(fileURLWithPath: "Examples/Studio.dxf")
    let plan = try PlanDrawing.read(url: url)
    let walls = plan.segments.filter { $0.layer == plan.preferredLayer }
    try expect(
        plan.mmPerUnit == 1 && plan.span == Point2(10400, 7000) && walls.count == 13 && plan.segments.count == 17,
        "DXF layers, units and closed paths")
    let model = try plan.model(from: walls, scale: 1, height: 2700, thickness: 150, slab: true)
    try expect(model.features[0].direction == Point2(-1, 0), "Wall retains source direction")
    let scene = try KernelScene.evaluate(model)
    let registered = try plan.model(
        from: walls, scale: 1, height: 2700, thickness: 150, slab: true, keepReference: true)
    let guide = registered.tracing!
    try expect(guide.segments.count == plan.segments.count, "DXF reference preserves unselected supported layers")
    try expect(
        simd_distance(
            guide.segments.first(where: { $0.a == registered.features[0].start })!.b, registered.features[0].end)
            < 1e-7,
        "Reference shares the wall transform")
    try expect(try Folio.decode(Folio.encode(registered)) == registered, "DXF underlay persistence")
    let gaps = DoorGap.suggestions(walls, scale: 1)
    try expect(gaps.map(\.width).sorted() == [900, 950, 950, 1000, 1100], "Door-size gaps on the imported plan")
    let doors = Set(gaps.map(\.id))
    let joined = try plan.model(from: walls, scale: 1, height: 2700, thickness: 150, slab: true, doors: doors)
    let built = try KernelScene.evaluate(joined)
    try expect(
        joined.features.count == 9 && OpeningSchedule(joined).entries.count == 5, "Only approved gaps receive headers")
    let rooms = try Enclosures(joined, scene: built, level: joined.building!.levels[0])
    try expect(rooms.rooms.count == 5, "Wall gaps become separate rooms")
    try mustReject("Stale approved gaps") {
        _ = try plan.model(
            from: Array(walls.dropFirst()), scale: 1, height: 2700, thickness: 150, slab: true, doors: doors)
    }
    try mustReject("Headerless high opening") {
        _ = try plan.model(from: walls, scale: 1, height: 2100, thickness: 150, slab: true, doors: doors)
    }
    let straight = [
        PlanSegment(a: Point2(0, 0), b: Point2(500, 0)), PlanSegment(a: Point2(1500, 0), b: Point2(2400, 0)),
    ]
    let crossing = PlanSegment(a: Point2(900, -500), b: Point2(900, 500))
    try expect(DoorGap.suggestions(straight + [crossing], scale: 1).isEmpty, "A crossing blocks an opening")
    try expect(scene.bodies.count == 14 && scene.bodies[0].volume == 1750 * 150 * 2700, "3D plan wall")
    try expect(scene.bodies.last?.volume == 10550 * 7150 * 150, "3D plan slab")
    let file = try String(contentsOf: url, encoding: .utf8)
    try mustReject("truncated DXF") { _ = try DXF.decode(Data(file.dropLast(5).utf8), name: "Test") }
    let curved = file.replacingOccurrences(of: " 20\n0\n", with: " 20\n0\n 42\n0.3\n")
    let partial = try DXF.decode(Data(curved.utf8), name: "Test")
    try expect(
        partial.segments.count < plan.segments.count && partial.notices.count > 1, "unsupported curved line reported")
    try mustReject("missing plan calibration") {
        _ = try plan.model(from: walls, scale: 0, height: 2, thickness: 1, slab: false)
    }
    let pixels = (0..<10000).map { i -> UInt8 in
        let y = i / 100
        let x = i % 100
        return ((10...15).contains(y) && (10...89).contains(x)) ? 0 : 255
    }
    let lines = try pixels.withUnsafeBufferPointer { try WallScan.detect($0, width: 100, height: 100) }
    try expect(
        lines.count == 1 && lines[0].a == Point2(10, 87) && lines[0].b == Point2(90, 87),
        "raster coordinate orientation")
    let sheet = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("pdf")
    var area = CGRect(x: 0, y: 0, width: 500, height: 300)
    guard let pdf = CGContext(sheet as CFURL, mediaBox: &area, nil) else {
        throw CADFailure("PDF fixture creation failed.")
    }
    for _ in 0..<2 {
        pdf.beginPDFPage(nil)
        pdf.setFillColor(gray: 0, alpha: 1)
        pdf.fill(CGRect(x: 80, y: 200, width: 300, height: 10))
        pdf.endPDFPage()
    }
    pdf.closePDF()
    let raster = try PlanDrawing.read(url: sheet, page: 2)
    let traced = try raster.referenceModel(scale: 4.25)
    let empty = try KernelScene.evaluate(traced)
    let page = traced.sheets.page(.floor, level: traced.building?.levels.first)
    let ref = try Linework(project: traced, scene: empty, page: page, token: CancelToken())
    try expect(ref.showsReference && empty.bodies.isEmpty && traced.tracing?.page == 2, "Trace-only PDF model")
    guard let layer = traced.tracing, let decoded = layer.image(inverted: false) else {
        throw CADFailure("Missing reference image")
    }
    let span = layer.upper - layer.lower
    try expect(
        abs(span.x - Double(decoded.width) * 4.25) < 1e-7 && layer.grayscale.count == decoded.width * decoded.height,
        "PDF registration preserves scale and page")
    let referenceSheet = try Bluebook.pdf(
        traced, scene: empty, book: traced.sheets, pages: [page], token: CancelToken())
    try expect(referenceSheet.starts(with: Data("%PDF".utf8)), "Reference-only PDF export")
    var damaged = traced
    damaged.tracing?.opacity = 2
    try mustReject("Invalid plan alpha") { _ = try Folio.encode(damaged) }
    try FileManager.default.removeItem(at: sheet)
    try expect(
        raster.pages == 2 && raster.segments.count == 1 && raster.mmPerUnit == nil
            && raster.segments[0].a.y > raster.maximum.y * 0.6, "PDF page and orientation")
    let png = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("png")
    guard let out = CGImageDestinationCreateWithURL(png as CFURL, "public.png" as CFString, 1, nil),
        let image = raster.image
    else { throw CADFailure("Image fixture failed.") }
    CGImageDestinationAddImage(out, image, nil)
    try expect(CGImageDestinationFinalize(out), "Write raster fixture")
    let scanned = try PlanDrawing.read(url: png)
    try FileManager.default.removeItem(at: png)
    try expect(scanned.segments.count == 1 && scanned.segments[0].a == raster.segments[0].a, "PNG orientation")
    var plans = [Project]()
    for drawing in [raster, scanned] {
        let building = try drawing.model(from: drawing.segments, scale: 4.25, height: 2800, thickness: 140,
            slab: true, options: true, keepReference: true)
        plans.append(building)
        let generated = try KernelScene.evaluate(building)
        try expect(generated.bodies.count == 2 && generated.bodies.allSatisfy { $0.fine.indexCount > 0 },
                   "Raster plan produces wall and floor mesh buffers")
    }
    for colors: (UInt8, UInt8) in [(240, 26), (180, 246)] {
        let adjusted = pixels.map { $0 == 0 ? colors.0 : colors.1 }
        let strokes = try adjusted.withUnsafeBufferPointer { try WallScan.plan($0, width: 100, height: 100) }
        try expect(strokes.count == 1 && strokes[0].a == lines[0].a && strokes[0].b == lines[0].b,
                   "Reversed and faint linework retain dimensions")
    }
    plans.append(try insertedPlan())
    print("PlanLift DXF, PDF and PNG conversion tests passed")
    return plans
}

// A nested block with a local origin, nonuniform scale, a quarter turn
// and a reversed duplicate. The unplaced definition is never model geometry.
func insertedPlan() throws -> Project {
    let groups = [
        "0 SECTION", "2 HEADER", "9 $INSUNITS", "70 6", "0 ENDSEC",
        "0 SECTION", "2 BLOCKS", "0 BLOCK", "2 Suite", "10 5", "20 4",
        "0 POLYLINE", "8 0", "70 1",
        "0 VERTEX", "10 5", "20 4", "0 VERTEX", "10 9", "20 4",
        "0 VERTEX", "10 9", "20 7", "0 VERTEX", "10 5", "20 7", "0 SEQEND",
        "0 LINE", "10 9", "20 4", "11 5", "21 4", "0 ENDBLK",
        "0 BLOCK", "2 Floor", "0 INSERT", "2 SUITE", "10 3", "20 2", "41 2", "42 1", "50 90",
        "0 ENDBLK", "0 ENDSEC", "0 SECTION", "2 ENTITIES",
        "0 INSERT", "8 A-WALL", "2 Floor", "10 100000", "20 300000", "0 ENDSEC", "0 EOF",
    ]
    let text = groups.map { $0.replacingOccurrences(of: " ", with: "\n") }.joined(separator: "\n")
    let plan = try DXF.decode(Data(text.utf8), name: "Nested")
    try expect(plan.span == Point2(3, 8) && plan.minimum == Point2(100000, 300002), "Insert transform")
    try expect(plan.layers == ["A-WALL"] && plan.segments.count == 4, "Inherited layer and no duplicate solids")
    try mustReject("Recursive block") {
        _ = try DXF.decode(Data(text.replacingOccurrences(of: "2\nSUITE", with: "2\nFloor").utf8), name: "Cycle")
    }
    let project = try plan.model(from: plan.segments, scale: plan.mmPerUnit ?? 0, height: 2750, thickness: 120,
        slab: true, keepReference: true)
    let scene = try KernelScene.evaluate(project)
    let page = project.sheets.page(.floor, level: project.building!.levels[0])
    let sheet = try Linework(project: project, scene: scene, page: page, token: CancelToken())
    try expect(sheet.showsReference && scene.bodies.count == 5, "Reference and solids are both available")
    try expect(scene.bodies[0].volume == 8000 * 120 * 2750, "Inserted and scaled wall")
    return project
}
