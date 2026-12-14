import Foundation

func exchangeTests() throws {
    var fixtures = [Feature.make(.block), Feature.make(.shell), Feature.make(.loft), Feature.make(.chamfer)]
    fixtures[1].rotation = 30
    fixtures[2].shift = Point2(5, 2)
    fixtures[2].origin = Point3(100, 10, 42)
    let p = Project(features: fixtures)
    let scene = try KernelScene.evaluate(p)
    var references = [String: [Double]]()
    for (index, f) in fixtures.enumerated() {
        let data = try scene.export(.step, ids: [f.id], tolerance: 0)
        if index == 0 || index == 3 {
            let recovered = try Feature.importPrism(data, format: .step, name: "Imported")
            let read = try KernelScene.evaluate(Project(features: [recovered]))
            try expect(read.bodies[0].volume == scene.bodies[index].volume, "Swift prism import")
        }
        let name = "part-\(index)"
        try data.write(to: URL(fileURLWithPath: ".build/\(name).step"))
        references[name] = [scene.bodies[index].volume, scene.bodies[index].area]
    }
    try JSONEncoder().encode(references).write(to: URL(fileURLWithPath: ".build/step-reference.json"))
    let all = Set(fixtures.map(\.id))
    let stl = try scene.export(.stl, ids: all, tolerance: 0.1)
    let facets = stl.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self) }
    try expect(stl.count == Int(facets) * 50 + 84, "STL buffer")
    let obj = try scene.export(.obj, ids: all, tolerance: 0.01)
    try expect(
        String(decoding: obj, as: UTF8.self).components(separatedBy: "o Body_").count == 5, "OBJ multiple bodies")
    let curved = Project.bearing
    let c = try KernelScene.evaluate(curved)
    try mustReject("curved STEP") { _ = try c.export(.step, ids: [curved.features[0].id], tolerance: 0) }
    print("Exchange buffer ownership, STEP fixtures and STL/OBJ tests passed")
}
