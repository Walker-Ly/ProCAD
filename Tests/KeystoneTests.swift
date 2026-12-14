import Foundation

func keystoneTests() throws {
    let base = URL(fileURLWithPath: ".build", isDirectory: true)
    let house = try Folio.decode(Folio.read(URL(fileURLWithPath: "Examples/Juniper House.procad")))
    var upstairs = Project(
        name: "Møller's study • 北",
        building: Building(levels: [
            Level(id: 1, name: "Ground", elevation: -50), Level(id: 2, name: "Upper", elevation: 3270),
        ]))
    let levels = upstairs.building!.levels
    var wall = Feature.part(.wall, level: levels[1])
    wall.rotation = 35
    wall.origin.x = 1900
    wall.component!.openings = [Aperture(kind: .window, start: 450, width: 1200, height: 1560, sill: 680)]
    upstairs.put(wall)
    var slab = Feature.part(.slab, level: levels[0])
    slab.name = "Floor '02'"
    upstairs.put(slab)
    var block = Feature.make(.block)
    block.visible = false
    var tool = Feature.make(.cylinder, origin: Point3(3, 0, 5))
    tool.size = Point3(5, 5, 25)
    tool.visible = false
    let cut = Feature(name: "Blind bore", operation: .cut, left: block.id, right: tool.id)
    upstairs.features += [block, tool, cut]
    let dxf = try PlanDrawing.read(url: URL(fileURLWithPath: "Examples/Studio.dxf"))
    let lines = dxf.segments.filter { $0.layer == dxf.preferredLayer }
    let studio = try dxf.model(
        from: lines, scale: 1, height: 2700, thickness: 150, slab: true,
        doors: Set(DoorGap.suggestions(lines, scale: 1).map(\.id)))
    for (name, project) in [
        ("Juniper", house), ("Kitchen", try Project.showroom()), ("Bearing", Project.bearing),
        ("Levels", upstairs), ("Studio", studio), ("Hillside", try Project.hillside()),
    ] {
        let scene = try KernelScene.evaluate(project)
        let visible = project.features.filter(\.visible)
        let selected = Set(visible.map(\.id))
        let bytes = try scene.export(.ifc, ids: selected, tolerance: 0, project: project)
        let text = String(decoding: bytes, as: UTF8.self)
        try expect(text.hasPrefix("ISO-10303-21;") && text.hasSuffix("END-ISO-10303-21;\n"), "IFC file delimiters")
        try expect(
            text.contains("FILE_SCHEMA(('IFC4'));") && !text.contains("IFCTRIANGULATEDFACESET"), "Exact IFC definitions"
        )
        let globalIDs = text.split(separator: "\n").filter { $0.contains("=IFCREL") || $0.contains("=IFCPROJECT(") }
            .compactMap { $0.split(separator: "'").dropFirst().first }
        try expect(
            !globalIDs.isEmpty && Set(globalIDs).count == globalIDs.count
                && globalIDs.allSatisfy { $0.count == 22 && "0123".contains($0.first!) },
            "IFC identifiers must use 22 characters and four leading zero bits")
        try expect(text.components(separatedBy: "IFCELEMENTQUANTITY(").count - 1 == visible.count, "IFC quantities")
        let openings = visible.reduce(0) { $0 + ($1.component?.openings.count ?? 0) }
        try expect(text.components(separatedBy: "IFCRELVOIDSELEMENT(").count - 1 == openings, "IFC wall openings")
        let file = base.appendingPathComponent(name + ".ifc")
        try bytes.write(to: file)
        let values = visible.map { f -> [String: String] in
            let b = scene.body(f.id)!
            return [
                "tag": String(f.id), "name": f.name, "material": f.finish.name, "volume": String(b.volume),
                "x": String(b.minPoint.x), "y": String(b.minPoint.y), "z": String(b.minPoint.z),
                "maxX": String(b.maxPoint.x), "maxY": String(b.maxPoint.y), "maxZ": String(b.maxPoint.z),
            ]
        }
        try JSONEncoder().encode(values).write(to: base.appendingPathComponent(name + "-quantities.json"))
        try mustReject("Empty IFC export") { _ = try Keystone(project).export(scene: scene, ids: []) }
    }
    var stale = house
    stale.features[0].size.z += 50
    let snapshot = try KernelScene.evaluate(house)
    try mustReject("Stale IFC project") { _ = try Keystone(stale).export(scene: snapshot, ids: [house.features[0].id]) }
    try mustReject("No IFC metadata") { _ = try snapshot.export(.ifc, ids: [house.features[0].id], tolerance: 0) }
    print("Keystone IFC4 solid, Unicode, level, opening and quantity fixtures passed")
}
