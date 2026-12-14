import Foundation
import simd

func walkTests() throws {
    let plan = try PlanDrawing.read(url: URL(fileURLWithPath: "Examples/Studio.dxf"))
    let project = try plan.model(
        from: plan.segments.filter { $0.layer == plan.preferredLayer }, scale: 1, height: 2700, thickness: 150,
        slab: true)
    let scene = try KernelScene.evaluate(project)
    let level = WalkPlan.levels(in: project)[0]
    let floor = try WalkPlan(project: project, scene: scene, level: level)
    let start = try floor.start()
    try expect(floor.allows(start.position) && floor.hasFloor && floor.ceiling == 2700, "Imported DXF spawn")
    let upstream = Point2(-2400, -1100)
    let downstream = Point2(900, -1100)
    try expect(floor.move(from: upstream, by: downstream - upstream) == downstream, "Walk through imported gap")
    let stop = floor.move(from: upstream - Point2(0, 1000), by: downstream - upstream)
    try expect(stop.x < -1449 && floor.allows(stop), "Imported wall blocks passage")
    let approach = upstream - Point2(0, 1000)
    let destination = downstream - Point2(0, 1000)
    let path = try floor.route(from: approach, to: destination)
    try expect(path.count > 1 && path.last == destination, "Detour through imported opening")
    for (p, q) in zip([approach] + path, path) {
        try expect(floor.clearPath(p, q), "Route must honor clearance")
    }
    let site = Project.courtyard
    let kitchen = try Project.showroom()
    for example in [site, kitchen] {
        let l = example.building!.levels[0]
        let p = try WalkPlan(project: example, scene: KernelScene.evaluate(example), level: l)
        var position = try p.start()
        for _ in 0..<500 {
            position.look(horizontal: 0.04, vertical: 0)
            position.walk(Point2(0, 1), seconds: 0.016, speed: 3300, in: p, collision: true)
            try expect(p.allows(position.position), "Camera stayed clear during curved movement")
        }
        var doc = example
        doc.stations = [ViewStation(name: "Entry", level: l.id, pose: position)]
        try expect(try Folio.decode(Folio.encode(doc)).stations?.first?.pose == position, "Bookmark persistence")
    }
    for angle in [0.0, 29, 90, 178, -70] {
        var m = Project(name: "Fixture", building: Building(levels: [level]))
        var slab = Feature.part(.slab, level: level)
        slab.size = Point3(8000, 8000, 150)
        var wall = Feature.part(.wall, level: level)
        wall.size = Point3(6000, 80, 2700)
        wall.rotation = angle
        wall.component!.openings = [
            Aperture(kind: .door, start: 1000, width: 900, height: 2100, sill: 0),
            Aperture(kind: .window, start: 3300, width: 1000, height: 1400, sill: 800),
        ]
        m.features = [slab, wall]
        let s = try KernelScene.evaluate(m)
        let plan = try WalkPlan(project: m, scene: s, level: level)
        let tangent = wall.direction
        let normal = Point2(-tangent.y, tangent.x)
        let door = wall.start + tangent * 1450
        let end = plan.move(from: door - normal * 1800, by: normal * 3600)
        try expect(simd_distance(end, door + normal * 1800) < 1e-7, "Rotated doorway passage")
        let detour = try plan.route(from: tangent * 800 - normal * 1000, to: tangent * 800 + normal * 1000)
        try expect(detour.count > 1, "Route around window through door or open end")
        let blocked = plan.move(from: tangent * 800 - normal * 1800, by: normal * 3600)
        try expect(abs(simd_dot(blocked, normal) + 215) < 0.1, "Window blocks a long movement")
        let gliding = plan.move(from: -normal * 500, by: normal * 1400 + tangent * 400)
        try expect(simd_dot(gliding, tangent) > 399 && plan.allows(gliding), "Slide along wall")
        let tall = try WalkPlan(project: m, scene: s, level: level, eyeHeight: 2050)
        try expect(!tall.allows(door), "Low head clearance")
        try expect(!plan.allows(.zero) && !plan.allows(Point2(9000, 0)), "Blocked and out of bounds map targets")
        let pose = WalkPose(position: door, yaw: angle * .pi / 180, pitch: 0.28)
        let camera = Camera.walking(pose, level: level)
        let size = CGSize(width: 1600, height: 1000)
        let (origin, ray) = camera.ray(at: CGPoint(x: 800, y: 500), size: size, bounds: Extents(scene: s, project: m))
        try expect(simd_distance(origin, pose.eye(on: level)) < 1e-8 && abs(ray.z - sin(0.28)) < 1e-8, "Eye ray")
        let point = origin + ray * 1000
        let pt = camera.project(point, size: size)!
        try expect(abs(pt.x - 800) < 1e-6 && abs(pt.y - 500) < 1e-6, "Reticle registration")
    }
    print("Traverse imported plan, collision, walking, projection and saved viewpoints passed")
}
