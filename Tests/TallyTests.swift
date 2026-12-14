import CoreGraphics
import Foundation

func tallyTests() throws {
    let source = try PlanDrawing.read(url: URL(fileURLWithPath: "Examples/Studio.dxf"))
    var model = try source.referenceModel(scale: 1)
    model.name = "Studio · 2D takeoff"
    model.tracing?.opacity = 0.94
    var book = model.sheets
    book.style = .blueprint
    book.author = "ProCAD Studio"
    book.job = "ST-001"
    book.issue = "Illustrative quantities"
    var page = book.pages[0]
    page.number = "Q-101"
    page.subtitle = "Finish and fixture study"
    let area = try MeasuredPath(
        .region,
        [
            Point2(-1000, -3300), Point2(5000, -3300), Point2(5000, -1050), Point2(3500, -1050),
            Point2(3500, 200), Point2(-1000, 200),
        ])
    let run = try MeasuredPath(
        .run, [Point2(-4800, 900), Point2(-4800, 3200), Point2(-1600, 3200), Point2(-1600, 900)])
    let lights = try MeasuredPath(
        .count, [Point2(-3800, -2300), Point2(-2200, -2300), Point2(-3800, -650), Point2(-2200, -650)])
    let supply = try MeasuredPath(.count, [Point2(3100, 1600), Point2(4500, 1600)])
    let outlets = try MeasuredPath(.count, [Point2(-750, 1900), Point2(1800, 1250), Point2(1800, 3000)])
    page.tally = [
        TallyItem(name: "Oak flooring", path: area, allowance: 8, rate: 48),
        TallyItem(name: "Crown molding", path: run, allowance: 10, rate: 9.5),
        TallyItem(name: "Recessed light", path: lights, symbol: .light, rate: 57.25),
        TallyItem(name: "Water point", path: supply, symbol: .water),
        TallyItem(name: "Outlet", path: outlets, symbol: .outlet, rate: 12.5),
    ]
    try expect(run.quantity == 7800 && area.quantity == 19_125_000 && area.length == 19000, "Tally net dimensions")
    try expect(lights.quantity == 4 && lights.hits(lights.points[1], tolerance: 0.2), "Tally counts")
    try expect(
        run.hits(Point2(-2800, 3200.01), tolerance: 0.5) && !run.hits(Point2(-3000, 901), tolerance: 12),
        "Open run hits")
    try expect(area.hits(Point2(-1000, 0), tolerance: 0.5), "Closed edge hit")
    try expect(page.pricedSubtotal == Decimal(string: "1339.45") && page.unpriced == 1, "Price and unpriced count")
    let flooring = page.items[0]
    try expect(
        abs(flooring.net(.imperial) * flooring.unitPrice(.imperial)! - 918) < 1e-9, "Quantity and rate conversion")
    var imperial = flooring
    imperial.rate = 2
    imperial.quotedIn = .imperial
    try expect(imperial.amount == Decimal(string: "444.66"), "Imperial area quote")
    try mustReject("self-intersection") {
        _ = try MeasuredPath(.region, [.zero, Point2(2, 2), Point2(0, 2), Point2(2, 0)])
    }
    try mustReject("invalid count locations") { _ = try MeasuredPath(.count, [.zero, .zero]) }
    try mustReject("empty trace") { _ = try MeasuredPath(.run, []) }
    try mustReject("repeated IDs") {
        var bad = page
        bad.tally = [flooring, flooring]
        try bad.validate()
    }
    try mustReject("negative rate") {
        var bad = flooring
        bad.rate = -1
        try bad.validate()
    }
    try mustReject("unmeasurable path on read") {
        _ = try JSONDecoder().decode(MeasuredPath.self, from: Data(#"{"kind":1,"points":[[0,0],[1,1],[2,2]]}"#.utf8))
    }
    var hidden = page
    hidden.hidden.append(.tally)
    hidden.tally![0].name = "=1+1"
    let all = String(decoding: try TallyReport.csv([page, hidden], units: .metric), as: UTF8.self)
    try expect(
        all.contains("\"'=1+1\"") && all.contains(",No\r\n") && all.contains("2678.9,"),
        "CSV neutralization and tally scope")
    book.save(page)
    model.drawings = book
    let bytes = try Folio.encode(model)
    let roundTrip = try Folio.decode(bytes)
    try expect(roundTrip == model && roundTrip.features.isEmpty, "2D-only quote and marks persisted")
    let level = model.building!.levels[0]
    for (i, item) in page.items.enumerated() {
        for target in item.targets {
            let design = TraceBuild(target)
            let candidate = try design.applying(item, on: page, level: level, in: model)
            let scene = try KernelScene.evaluate(candidate)
            let stored = candidate.sheets.pages[0]
            let savedItem = stored.items[i]
            try expect(
                savedItem.existingParts(in: candidate).count == scene.bodies.count,
                "Trace to model assembly link")
            try expect(
                stored.pricedSubtotal == page.pricedSubtotal && candidate.building?.rates.isEmpty == true,
                "Manual and modeled pricing remain separate")
            switch item.path.kind {
            case .region:
                try expect(
                    scene.bodies.count == 1 && abs(scene.bodies[0].volume / design.height - area.quantity) < 1e-6,
                    "Area of extruded region")
            case .run:
                try expect(
                    scene.bodies.count == 3 && candidate.features.reduce(0) { $0 + $1.size.x } == 7800,
                    "Line run retains segment lengths")
            case .count:
                try expect(
                    scene.bodies.count == 4 && candidate.features.allSatisfy { $0.downlight != nil },
                    "Every measured light becomes a fixture")
            }
            try mustReject("build overlapping copy by mistake") {
                _ = try design.applying(savedItem, on: stored, level: level, in: candidate)
            }
            try expect(try Folio.decode(Folio.encode(candidate)) == candidate, "Saved assembly link")
        }
    }
    var garden = page
    garden.tally![2].symbol = .planting
    var base = model
    base.drawings?.save(garden)
    var planting = TraceBuild(.part(.tree))
    let row = try planting.applying(garden.items[2], on: garden, level: level, in: base)
    try expect(
        row.features.map(\.xy) == lights.points && row.features.allSatisfy { $0.operation == .tree },
        "Planted count coordinates")
    planting.followGrade = true
    try mustReject("grade required but unavailable") {
        _ = try planting.applying(garden.items[2], on: garden, level: level, in: base)
    }
    try mustReject("stale measurement") {
        _ = try TraceBuild(.downlight).applying(page.items[2], on: page, level: level, in: base)
    }
    try mustReject("unmapped symbol") {
        _ = try TraceBuild(.downlight).applying(page.items[4], on: page, level: level, in: model)
    }
    let group = try KernelScene.evaluate(model)
    let linework = try Linework(project: model, scene: group, page: page, token: CancelToken())
    let sheet = Bluebook(model, model: linework, page: page, book: book)
    try sheet.validateExport()
    try mustReject("No model outlines in a reference-only drawing") { _ = try sheet.outlines() }
    let lineData = try sheet.outlines(includeDraft: true)
    try lineData.write(to: URL(fileURLWithPath: ".build/Studio Takeoff.dxf"))
    let parsed = try DXF.decode(lineData, name: "Reopened takeoff")
    try expect(parsed.mmPerUnit == 1 && parsed.segments.count == 9, "Reopen straight 2D geometry")
    try expect(parsed.segments.filter { $0.layer == "G-QTO-1-AREA" }.count == 6, "Closed trace boundary")
    var drawing = page
    drawing.annotations = [
        DraftMark(kind: .line, a: DraftPin(.zero), b: DraftPin(Point2(123, 456))),
        DraftMark(kind: .rectangle, a: DraftPin(.zero), b: DraftPin(Point2(500, 700))),
        DraftMark(kind: .circle, a: DraftPin(Point2(100, -200)), b: DraftPin(Point2(400, 200))),
        DraftMark(kind: .note, a: DraftPin(.zero), b: DraftPin(.zero), text: "Excluded note"),
    ]
    let drafted = try Bluebook(model, model: linework, page: drawing, book: book).outlines(includeDraft: true)
    try drafted.write(to: URL(fileURLWithPath: ".build/Primitive geometry.dxf"))
    try expect(!String(decoding: drafted, as: UTF8.self).contains("Excluded note"), "Paper-space text not disclosed")
    drawing.hidden.append(.tally)
    let marksOnly = try Bluebook(model, model: linework, page: drawing, book: book).outlines(includeDraft: true)
    try expect(!String(decoding: marksOnly, as: UTF8.self).contains("G-QTO"), "Hidden trace privacy")
    drawing.annotations[1].b = drawing.annotations[1].a
    try mustReject("Collapsed boundary DXF") {
        _ = try Bluebook(model, model: linework, page: drawing, book: book).outlines(includeDraft: true)
    }
    try expect(linework.count == 0 && linework.showsReference, "Measured reference independent of solids")
    try bytes.write(to: URL(fileURLWithPath: ".build/Studio Takeoff.procad"))
    try TallyReport.csv([page], units: model.units).write(to: URL(fileURLWithPath: ".build/Studio Takeoff.csv"))
    try Bluebook.pdf(model, scene: group, book: book, pages: [page], token: CancelToken())
        .write(to: URL(fileURLWithPath: ".build/Studio Takeoff.pdf"))
    try sheet.png(longEdge: 1620).write(to: URL(fileURLWithPath: ".build/tally.png"))
    print("Tally measurements, independent quantities, USD pricing, invalid paths and document round trips passed")
}
