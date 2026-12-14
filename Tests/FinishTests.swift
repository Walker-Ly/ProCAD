import Foundation

func finishCostTests() throws {
    let level = Level(name: "Office", elevation: 0)
    var floor = Feature.part(.flooring, level: level)
    floor.size = Point3(4000, 5000, 16)
    var a = Project(name: "Cost check", features: [floor], building: Building(levels: [level], units: .metric))
    let scene = try KernelScene.evaluate(a)
    var b = a.styled([.flooring: .squareTile])
    let demo = FinishComparison(a: a, b: b, scene: scene)
    try expect(demo.exampleCount == 2 && demo.delta != nil && demo.delta! < 0, "Demo difference")
    b.finishBook.examples = false
    let incomplete = FinishComparison(a: a, b: b, scene: scene)
    try expect(incomplete.delta == nil && incomplete.missingChanges == 2, "Missing prices do not become savings")
    try b.finishBook.set(FinishRate(key: FinishKey(.flooring, .oakBoards), units: .metric, price: 30, allowance: 10))
    try b.finishBook.set(FinishRate(key: FinishKey(.flooring, .squareTile), units: .metric, price: 42, allowance: 5))
    let priced = FinishComparison(a: a, b: b, scene: scene)
    try expect(priced.subtotalA == 660 && priced.subtotalB == 882 && priced.delta == 222, "Line level calculation")
    let forecast = SwatchForecast(priced, project: b, scene: scene, ids: [0])
    try expect(
        forecast?.delta(applying: .oakBoards) == 0 && forecast?.delta(applying: .squareTile) == 222,
        "Price preview parity")
    try expect(forecast?.delta(applying: .walnut) == nil, "Unpriced sample cannot show a cost preview")
    let kitchen = try Project.showroom()
    let kernel = try KernelScene.evaluate(kitchen)
    let alt = kitchen.looks![1].apply(to: kitchen)
    let actual = FinishComparison(a: kitchen, b: alt, scene: kernel)
    let subset = alt.features.indices.filter { alt.features[$0].component?.category == .cabinet }.prefix(26)
    let projected = SwatchForecast(actual, project: alt, scene: kernel, ids: Array(subset))
    var checkPlan = alt
    for i in subset { checkPlan.features[i].finish = .ink }
    try expect(
        projected?.delta(applying: .ink) == FinishComparison(a: kitchen, b: checkPlan, scene: kernel).delta,
        "Mixed assembly price preview")
    b.building?.units = .imperial
    try expect(FinishComparison(a: a, b: b, scene: scene).delta == 222, "Quote values invariant across units")
    let csv = String(decoding: priced.csv(labels: ("=FORMULA()", "Option B")), as: UTF8.self)
    try expect(csv.contains("660,882,222") && csv.contains("'=FORMULA()"), "Safe comparison export")
    let saved = try Folio.decode(Folio.encode(b))
    try expect(saved == b && FinishComparison(a: a, b: saved, scene: scene).delta == 222, "Persisted price edits")
    var bad = b
    bad.pricing?.rates[0].price = -1
    try mustReject("Invalid finish quote") { _ = try Folio.encode(bad) }
    bad = b
    bad.pricing?.rates.append(b.finishBook.rates[0])
    try mustReject("Duplicate quote") { _ = try Folio.encode(bad) }
    b.features[0].visible = false
    try expect(FinishComparison(a: a, b: b, scene: scene).delta == -660, "Hidden line removed from B")
    var wall = Feature.part(.wall, level: level)
    wall.size = Point3(4000, 120, 2800)
    wall.component!.openings = [Aperture(kind: .door, start: 1500, width: 1000, height: 2200, sill: 0)]
    a.features.append(wall)
    b = a.styled([.flooring: .squareTile])
    b.pricing = saved.pricing
    let updated = try KernelScene.evaluate(a)
    let shared = FinishComparison(a: a, b: b, scene: updated)
    try expect(shared.partial && shared.missingA == 1 && shared.delta == 222, "Unpriced unchanged lines cancel")
    try expect(
        abs(shared.lines.first(where: { $0.key.category == .wall })!.quantityA - 9) < 1e-8, "Wall opening deduction")
    var slab = Feature.part(.slab, level: level)
    slab.size = Point3(4000, 5000, 150)
    slab.finish = .squareTile
    a.features.append(slab)
    let complete = try KernelScene.evaluate(a)
    let combined = FinishComparison(a: a, b: a, scene: complete)
    try expect(combined.skippedSlab && !combined.usesSlab && combined.lines.count == 2, "No double priced slab")
    a.features[0].visible = false
    let proxy = FinishComparison(a: a, b: a, scene: complete)
    try expect(
        proxy.usesSlab && proxy.lines.first { $0.key.category == .flooring }?.quantityA == 20, "Gross slab-top finish")
    var lengths = Project(building: Building(levels: [level]))
    for n in [100.1, 200.2, 300.3] {
        var trim = Feature.part(.baseboard, level: level)
        trim.size.x = n
        trim.visible = n < 300
        lengths.put(trim)
    }
    lengths.finishBook.examples = false
    let trimModel = try KernelScene.evaluate(lengths)
    var one = lengths
    for i in one.features.indices { one.features[i].visible.toggle() }
    let mixed = FinishComparison(a: lengths, b: one, scene: trimModel)
    try expect(mixed.delta == 0 && mixed.missingChanges == 0, "Equivalent quantities with different grouping")
    try expect(
        SwatchForecast(mixed, project: one, scene: trimModel, ids: [2])?.delta(applying: .pearl) == 0,
        "Unpriced swatch grouping")
    print("Finish quotes, opening deductions, unit conversion, partial and visibility comparisons passed")
}
