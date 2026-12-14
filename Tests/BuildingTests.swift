import Foundation
import simd

func buildingTests() throws {
    let imperial = DrawingUnits.imperial
    let metric = DrawingUnits.metric
    try expect(Project.blueprint().units == imperial, "Direct blueprint uses feet and inches")
    for template in ProjectTemplate.allCases where template != .mechanical {
        let newProject = try template.makeProject(includeStarter: false)
        try expect(newProject.units == imperial, "New project uses feet and inches: \(template)")
        let metricProject = try template.makeProject(units: metric, includeStarter: false)
        try expect(try Folio.decode(Folio.encode(metricProject)).units == metric, "Saved metric project: \(template)")
    }
    for (s, mm) in [
        ("8' 6 1/2\"", 2603.5), ("8'-6 1/2\"", 2603.5), ("-2' 6\"", -762), ("96 in", 2438.4), ("2.4 m", 2400),
        ("5.5", 1676.4), ("1/2\"", 12.7),
    ] {
        try expect(abs(try imperial.parse(s) - mm) < 1e-7, "Architectural parsing \(s)")
        try expect(abs(try metric.parse(imperial.length(mm)) - mm) < 0.8, "Architectural display")
    }
    for s in ["1/0\"", "-1'-15\"", "NaN", "abc", "4' 1 2\""] {
        try mustReject("malformed length \(s)") { _ = try imperial.parse(s) }
    }
    var plan = Project.courtyard
    try expect(try Folio.decode(Folio.encode(plan)) == plan, "Building document")
    let site = plan.building!
    let scene = try KernelScene.evaluate(plan)
    let page = DrawingPage(kind: .floor, level: site.levels[0])
    let token = CancelToken()
    let outline = try Linework(project: plan, scene: scene, page: page, token: token)
    let plot = Bluebook(plan, model: outline, page: page, book: plan.sheets)
    var high = page
    high.cut = 2400
    let above = try Linework(project: plan, scene: scene, page: high, token: token)
    try expect(
        outline.openings.filter { $0.aperture.kind == .window }.count == 8
            && outline.openings.filter { $0.aperture.kind == .door }.count == 5, "Cut at openings")
    try expect(above.openings.isEmpty, "Cut above openings")
    let dxf = try plot.outlines()
    let exported = try DXF.decode(dxf, name: "Outlines")
    try expect(exported.mmPerUnit == 1 && exported.layers.contains("A-CUT"), "2D DXF export")
    let data = try Bluebook.pdf(plan, scene: scene, book: plan.sheets, pages: [page], token: token)
    try data.write(to: URL(fileURLWithPath: ".build/plan-sheet.pdf"))
    try dxf.write(to: URL(fileURLWithPath: ".build/plan-outline.dxf"))
    let wall = plan.features.first { $0.component?.category == .wall }!
    let net = wall.component!.openings.reduce(wall.size.x * wall.size.z) { $0 - $1.width * $1.height }
    try expect(abs(scene.body(wall.id)!.volume - net * wall.size.y) < 1e-4, "Real opening volume")
    let girder = plan.features.first { $0.component?.category == .girder }!
    let section = SectionProperties(girder)!
    try expect(abs(section.area * girder.size.x - scene.body(girder.id)!.volume) < 1e-4, "I-section area")
    let base = plan.building!.levels[0]
    var stud = Feature.part(.stud, level: base)
    stud.size = Point3(30, 100, 2400)
    let rect = SectionProperties(stud)!
    try expect(rect.ix == 2_500_000 && rect.iy == 225000, "Principal area moments")
    let framing = try FramingRun(first: stud, count: 10, spacing: 400).members()
    try expect(Set(framing.map(\.id)).count == 10 && framing.last!.origin.x == 3600, "On-center framing")
    try plan.setElevation(base.id, to: 350)
    let changed = try KernelScene.evaluate(plan, prior: scene)
    let changedCount = plan.features.filter { $0.component?.level == base.id }.count
    try expect(Int(changed.view.rebuilt) == changedCount && plan[wall.id]?.origin.z == 350, "Level propagation")
    plan.building!.rates = [Rate(category: .wall, units: .metric, unitPrice: 50, wastePercent: 10)]
    let ledger = Ledger(project: plan, scene: changed)
    let walls = ledger.lines.first { $0.category == .wall }!
    try expect(walls.windowCount == 8 && walls.doorCount == 5 && walls.count == 8, "Opening schedule")
    try expect(abs(walls.quantity * 55 - ledger.subtotal) < 1e-6 && ledger.missing > 0, "Priced quantity")
    plan.building!.units = .imperial
    let converted = Ledger(project: plan, scene: changed)
    try expect(abs(converted.subtotal - ledger.subtotal) < 1e-6, "Rate invariant on unit switch")
    try expect(String(decoding: converted.csv(), as: UTF8.self).contains("ft²"), "Takeoff CSV units")
    let kitchen = try Project.showroom()
    let model = try KernelScene.evaluate(kitchen)
    try expect(kitchen.looks?.count == 3 && model.bodies.count > 240, "Showroom design variants")
    for look in kitchen.looks ?? [] {
        let value = look.apply(to: kitchen)
        try expect(try KernelScene.evaluate(value, prior: model).view.rebuilt == 0, "Finish-only change reused kernel")
        try expect(try Folio.decode(Folio.encode(value)) == value, "Persisted option data")
    }
    print("Building, openings, levels, framing, engineering properties and quantity tests passed")
}
