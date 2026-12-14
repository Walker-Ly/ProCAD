import Foundation

func expect(_ condition: @autoclosure () throws -> Bool, _ label: String) throws {
    if try !condition() { throw CADFailure("Failed test — " + label) }
}
func mustReject(_ label: String, _ work: () throws -> Void) throws {
    do { try work() } catch { return }
    throw CADFailure("Expected rejection — " + label)
}

@main
struct ModelTests {
    static func main() throws {
        #if PLAN_RENDER_TESTS
        let imports = try planTests()
        try walkTests()
        try planRenderTests(imports)
        #else
        try planTests()
        try exchangeTests()
        try keystoneTests()
        try buildingTests()
        try reviewTests()
        try finishCostTests()
        try walkTests()
        try groundsTests()
        try gradeTests()
        try drawingTests()
        try tallyTests()
        let project = Project.bearing
        var custom = project
        let original = try Data(contentsOf: URL(fileURLWithPath: "ProCAD/ProVision/Surfaces.png"))
        let sample = try SurfaceSample.make(original, name: "Custom sample")
        custom.samples = [sample]
        custom.features[0].finish = sample.finish(repeatMM: 425, angle: 30)
        try expect(try Folio.decode(Folio.encode(custom)) == custom, "Embedded surface round trip")
        custom.samples = nil
        try mustReject("missing sample") { _ = try Folio.encode(custom) }
        try mustReject("invalid sample") { _ = try SurfaceSample.make(Data(), name: "Empty") }
        let bytes = try Folio.encode(project)
        try expect(try Folio.decode(bytes) == project, "document round trip")
        var damaged = bytes
        damaged[damaged.count - 2] ^= 0x01
        for data in [damaged, Data(bytes.dropLast()), Data(), Data("ProCAD 2 x\n".utf8)] {
            try mustReject("damaged or unsupported document") { _ = try Folio.decode(data) }
        }
        var bad = project
        bad.features.append(project.features[0])
        try mustReject("duplicate id") { _ = try Folio.encode(bad) }
        bad = project
        bad.features[0].origin.z = .nan
        try mustReject("non-finite geometry") { _ = try KernelScene.evaluate(bad) }
        let recovery = Recovery(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let id = UUID()
        recovery.checkpoint(Project(), id: id) { fatalError($0) }
        recovery.checkpoint(project, id: id) { fatalError($0) }
        try expect(
            try recovery.list().map { $0.resolvingSymlinksInPath() } == [
                recovery.location(id).resolvingSymlinksInPath()
            ], "serialized checkpoints")
        try expect(try Folio.decode(Folio.read(recovery.location(id))) == project, "latest recovery")
        try recovery.discard(id)
        try expect(try recovery.list().isEmpty, "discard own checkpoint")
        try FileManager.default.removeItem(at: recovery.location(id).deletingLastPathComponent())
        let a = try KernelScene.evaluate(project)
        try expect(a.bodies.count == 14 && a.bodies[0].volume > 0, "Swift to Rust layout")
        let b = try KernelScene.evaluate(project, prior: a)
        try expect(b.view.rebuilt == 0 && b.bodies[0].generation == a.bodies[0].generation, "incremental graph")
        var revised = project
        revised.features[0].size.z = 11
        let c = try KernelScene.evaluate(revised, prior: b)
        try expect(c.view.rebuilt == 1 && c.bodies[0].volume < a.bodies[0].volume, "local edit")
        let token = CancelToken()
        token.cancel()
        try mustReject("canceled") { _ = try KernelScene.evaluate(project, token: token) }
        var sketch = Feature.make(.extrude)
        sketch.constraints = [Constraint(kind: .distance, a: 0, b: 1, value: 70)]
        let d = try KernelScene.evaluate(Project(features: [sketch]))
        let solved = d.solved(sketch.id)
        try expect(abs(solved[1].x - solved[0].x - 70) < 1e-7, "constraint marshaling")
        print("Folio, recovery and Swift/C/Rust transaction tests passed")
        #endif
    }
}
