import Foundation
import Metal
import simd

// Exercise the same scene and offscreen rendering path used by ProVision.
func planRenderTests(_ imports: [Project]) throws {
    let plan = try PlanDrawing.read(url: URL(fileURLWithPath: "Examples/Studio.dxf"))
    let walls = plan.segments.filter { $0.layer == plan.preferredLayer }
    let model = try plan.model(from: walls, scale: 1, height: 2700, thickness: 150, slab: true,
        options: true, keepReference: true, doors: Set(DoorGap.suggestions(walls, scale: 1).map(\.id)))
    let scene = try KernelScene.evaluate(model, prior: KernelScene.evaluate(Project()))
    let bounds = Extents(scene: scene, project: model)
    try expect(bounds.span.z == 2850 && scene.bodies.count == model.visibleCount, "Imported camera bounds")
    try expect(scene.bodies.allSatisfy { $0.fine.indexCount > 0 && $0.draft.indexCount > 0 }, "Renderable buffers")
    let source = URL(fileURLWithPath: "ProCAD/ProVision/ProVision.metal.txt")
    let renderer = try ProVision(device: VisionDevice(source: source))
    var settings = ViewSettings()
    settings.grid = false
    settings.camera.fit(bounds, aspect: 1.5)
    func image(_ project: Project) throws -> Data {
        let input = RenderInput(scene: scene, project: project, settings: settings)
        return try ProVision.png(renderer.photo(input, width: 600, height: 400))
    }
    var empty = model
    for i in empty.features.indices { empty.features[i].visible = false }
    let baseline = try image(empty)
    let rendered = try image(model)
    try expect(rendered != baseline, "Plan must render geometry over background")
    try expect(try image(model.looks![1].apply(to: model)) != rendered, "Imported finishes reach ProVision")
    let sourcePixels: [UInt8] = (0..<256 * 192).map { index in
        let x = index % 256
        let y = index / 256
        let wall = (20...235).contains(x) && (22...26).contains(y)
        return wall ? 222 : 16
    }
    let strokes = try sourcePixels.withUnsafeBufferPointer { try WallScan.plan($0, width: 256, height: 192) }
    let raster = PlanDrawing(name: "Reversed", segments: strokes, minimum: .zero, maximum: Point2(256,192))
    let scanned = try raster.model(from: strokes, scale: 36, height: 2700, thickness: 140, slab: true)
    for built in imports + [scanned] {
        let geometry = try KernelScene.evaluate(built, prior: scene)
        let extents = Extents(scene: geometry, project: built)
        settings.camera.fit(extents, aspect: 1.5)
        var muted = built
        for i in muted.features.indices where muted.features[i].operation == .wall {
            muted.features[i].visible = false
        }
        func pixels(_ project: Project) throws -> Data {
            let input = RenderInput(scene: geometry, project: project, settings: settings)
            let photo = try renderer.photo(input, width: 600, height: 400)
            guard let data = photo.dataProvider?.data else { throw CADFailure("No pixels") }
            return data as Data
        }
        let wallPixels = try pixels(built)
        let floorPixels = try pixels(muted)
        let changed = zip(wallPixels, floorPixels).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 5 ? 1 : 0) }
        try expect(changed > 3000, "Imported walls must cover visible pixels beyond the slab")
    }
    print("PlanLift offscreen Metal render checks passed")
}
