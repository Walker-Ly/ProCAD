import XCTest
import simd

@testable import ProCAD

final class LivePlanTests: XCTestCase {
    func testRoomQuantitiesAndDoorEditing() throws {
        var model = Project.blueprint()
        let level = model.building!.levels[0]
        let wall = try model.placeRoom(
            from: Point2(6000, 4000), to: .zero, level: level, thickness: 150, height: 2700, finish: .plaster,
            floor: true)
        let base = try KernelScene.evaluate(model)
        let volumes = base.bodies.map(\.volume)
        XCTAssertEqual(volumes.prefix(4).reduce(0, +), (6000 * 4000 - 5700 * 3700) * 2700.0, accuracy: 0.01)
        XCTAssertEqual(volumes[4], 5700 * 3700 * 15.0, accuracy: 0.01)
        let door = try model.placeOpening(
            .door, inWall: wall.id, at: Point2(1100, 75), width: 900, height: 2100, sill: 0, hinge: true, angle: 90)
        let pane = try model.placeOpening(
            .window, inWall: wall.id, at: Point2(3200, 75), width: 1500, height: 1200, sill: 900, hinge: true, angle: 90
        )
        let built = try KernelScene.evaluate(model, prior: base)
        XCTAssertEqual(built.view.rebuilt, 3)
        XCTAssertEqual(built.bodies[0].volume, volumes[0] - (900 * 2100 + 1500 * 1200) * 150.0, accuracy: 0.01)
        XCTAssertEqual(model[door.id]?.component?.category, .doorLeaf)
        XCTAssertEqual(model[pane.id]?.component?.category, .glazing)
        var changed = model
        changed.features[0].component!.openings[1].width = 1250
        changed.features[0].rotation = 37
        changed.features[0].origin.x += 1000
        changed.features[0].origin.z = 420
        XCTAssertThrowsError(try KernelScene.evaluate(changed))
        changed = try changed.updatingMounts(from: model)
        let updated = try XCTUnwrap(changed[pane.id])
        XCTAssertEqual(updated.size.x, 1250)
        XCTAssertEqual(updated.origin.z, 1320)
        XCTAssertEqual(updated.rotation, 37)
        XCTAssertEqual(changed[door.id]?.rotation ?? 0, 127, accuracy: 1e-9)
        _ = try KernelScene.evaluate(changed)
        var removed = changed
        removed.features[0].component!.openings.removeFirst()
        removed = try removed.updatingMounts(from: changed)
        XCTAssertNil(removed[door.id])
        XCTAssertNotNil(removed[pane.id])
        removed.features.removeFirst()
        removed = try removed.updatingMounts(from: changed)
        XCTAssertNil(removed[pane.id])
        _ = try KernelScene.evaluate(removed)
        XCTAssertEqual(try Folio.decode(Folio.encode(changed)), changed)
    }

    func testRejectOverlapsAndMissingHosts() throws {
        var p = Project.blueprint()
        let level = p.building!.levels[0]
        let wall = Feature.part(.wall, level: level)
        p.put(wall)
        _ = try p.placeOpening(
            .window, inWall: wall.id, at: .zero, width: 1200, height: 1100, sill: 850, hinge: true, angle: 90)
        let before = p
        for point in [Point2(1000, 0), Point2(1900, 0), Point2(-400, 0)] {
            XCTAssertThrowsError(
                try p.placeOpening(
                    .door, inWall: wall.id, at: point, width: 900, height: 2100, sill: 0, hinge: false, angle: -90))
        }
        XCTAssertEqual(before, p)
        p.features.removeFirst()
        XCTAssertThrowsError(try Folio.encode(p))
    }

    func testFurnitureIsOnePlacement() throws {
        var p = Project.blueprint()
        let level = p.building!.levels[0]
        let kit = FixtureKit(level: level, kind: .sofa)
        let parts = try kit.parts()
        try p.addAssembly("Sofa", parts, level: level)
        p.groups[0].fixture = true
        let id = parts.last!.id
        _ = try p.reposition(id, at: Point2(4000, 500), turn: 90)
        for (before, after) in zip(parts, p.features) {
            XCTAssertEqual(after.rotation, 90)
            XCTAssertEqual(simd_distance(after.xy, Point2(4000 - before.xy.y, 500 + before.xy.x)), 0, accuracy: 1e-6)
        }
        _ = try KernelScene.evaluate(p)
    }
}
