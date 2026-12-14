import Foundation
import simd

func groundsTests() throws {
    let house = try Project.juniper()
    let scene = try KernelScene.evaluate(house)
    let level = house.building!.levels[0]
    let roof = house.features.first { $0.operation == .gable }!
    let area = 10.95 * hypot(7.55, 7.55 * 5.5 / 12)
    let roofVolume = 10950.0 * 7550 * 156
    try expect(abs(scene.body(roof.id)!.volume - roofVolume) < 0.001, "Roof prism volume across FFI")
    let ledger = Ledger(project: house, scene: scene)
    try expect(abs(ledger.lines.first { $0.category == .gableRoof }!.quantity - area) < 1e-7, "Sloped roof takeoff")
    try expect(ledger.lines.first { $0.category == .tree }?.quantity == 6, "Tree count")
    let approach = try WalkPlan(project: house, scene: scene, level: level)
    let route = try ClientRoute(project: house, scene: scene, stations: house.stations!, speed: 1580, pause: 0.8)
    try expect(route.duration > 6 && route.distance > 12000, "Guided path length")
    try expect(route.pose(at: 0).position == house.stations!.first!.position, "Guided start")
    try expect(route.pose(at: route.duration).position == house.stations!.last!.position, "Guided end")
    for t in stride(from: 0.0, through: route.duration, by: 1.0 / 60) {
        let p = route.pose(at: t)
        try expect(approach.allows(p.position), "Tour crosses a wall at \(t)")
        try expect(simd_distance(p.position, route.pose(at: t + 1.0 / 60).position) < 27, "Tour motion discontinuity")
    }
    try mustReject("Single viewpoint route") {
        _ = try ClientRoute(project: house, scene: scene, stations: [house.stations![0]], speed: 1500, pause: 1)
    }
    try expect(approach.ceiling == nil, "Outdoor canopy disabled")
    for station in house.stations ?? [] {
        try expect(approach.allows(station.position), "Clear saved location " + station.name)
    }
    var step = Point2(0, -7590)
    for _ in 0..<68 { step = approach.move(from: step, by: Point2(0, 100)) }
    try expect(step.y > -1000, "Entry path through nested front openings")
    let openings = OpeningSchedule(house)
    try expect(openings.entries.count == 9, "Cladding must not double the door schedule")
    let stock = house.features.first { $0.component?.category == .wall }!
    let layer = try stock.skin(inside: false, thickness: 20, finish: .cedar)
    try expect(layer.component!.openings[0].id != stock.component!.openings[0].id, "Skin cutout IDs")
    try expect(layer.origin.y == stock.origin.y - 85, "Right-hand skin offset")
    var bad = RoofSet(level: level)
    bad.pitch = 0
    try mustReject("Flat gable") { _ = try bad.parts() }
    var row = PlantingRow(level: level)
    row.start = Point2(300, 450)
    row.end = Point2(3300, 4450)
    row.spacing = 1200
    let plants = try row.places()
    try expect(
        plants.count == 6 && plants[0].xy == row.start && plants.last!.xy == row.end, "Equal-spaced row with endpoints")
    row.spacing = 2
    try mustReject("Oversize planting count") { _ = try row.places() }
    var parcel = Project(building: Building(levels: [level], units: .metric))
    let path = [
        Point2(0, 0), Point2(4000, 0), Point2(4000, 2000), Point2(1000, 2000), Point2(1000, 3000), Point2(0, 3000),
    ]
    let f = try Feature.zone(.paving, level: level, points: path, depth: 55, finish: .sandstone)
    parcel.put(f)
    let pathScene = try KernelScene.evaluate(parcel)
    try expect(f.planOutline(pathScene) == path, "Path outline")
    try expect(Ledger(project: parcel, scene: pathScene).lines.first?.quantity == 9, "Concave paving quantity")
    parcel.features[0].profile.swapAt(1, 5)
    try mustReject("Crossed parcel") { _ = try KernelScene.evaluate(parcel) }
    for kind in FixtureKit.Kind.allCases {
        let kit = FixtureKit(level: level, kind: kind)
        let parts = try kit.parts()
        var interior = Project()
        try interior.addAssembly(kind.rawValue, parts, level: level)
        let assembled = try KernelScene.evaluate(interior)
        let clashes = try Coordination(interior, scene: assembled, token: CancelToken())
        try expect(clashes.collisions.isEmpty, "Member interference in \(kind.rawValue)")
    }
    let alt = house.looks![1].apply(to: house)
    let cost = FinishComparison(a: house, b: alt, scene: scene)
    try expect(cost.delta != nil && cost.delta != 0, "Exterior finish prices")
    try expect(
        try KernelScene.evaluate(alt, prior: scene).view.rebuilt == 0,
        "Changing landscape finishes should not rebuild geometry")
    let file = try Folio.encode(house)
    try expect(try Folio.decode(file) == house, "Site round trip")
    try file.write(to: URL(fileURLWithPath: ".build/Juniper House.procad"))
    print("Ridge, Grove, landscape areas, planting, assembly kits, facade, site walkthrough and material tests passed")
}
