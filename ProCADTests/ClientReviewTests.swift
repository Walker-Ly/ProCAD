import Foundation
import Metal
import XCTest
import simd

@testable import ProCAD

final class ClientReviewTests: XCTestCase {
    @MainActor func testEnclosedAlternativeCannotTrapVisitor() throws {
        let l = Level(name: "Showroom", elevation: 0)
        let floor = Feature.part(.slab, level: l)
        var obstruction = Feature.part(.wall, level: l)
        obstruction.size = Point3(320, 320, 2200)
        obstruction.visible = false
        var project = Project(features: [floor, obstruction], building: Building(levels: [l]))
        var blocked = project
        blocked.features[0].visible = false
        blocked.features[1].visible = true
        let look = Look("Obstructed", project: blocked)
        project.looks = [look]
        let scene = try KernelScene.evaluate(project)
        let visit = try WalkSession(project: project, scene: scene, device: VisionDevice())
        let eye = visit.motion.pose
        visit.setAlternative(look.id)
        XCTAssertNil(visit.bID)
        XCTAssertNotNil(visit.message)
        XCTAssertEqual(visit.project, project)
        visit.setReference(look.id)
        visit.show(true)
        XCTAssertFalse(visit.showingA)
        XCTAssertEqual(visit.motion.pose, eye)
        XCTAssertTrue(visit.plan.allows(eye.position))
        XCTAssertThrowsError(try visit.matchingViews())
        visit.close()
    }

    @MainActor func testUndoCanRestoreEntryImageAndPrice() throws {
        let l = Level(name: "Ground", elevation: 0)
        let image = try Data(contentsOf: XCTUnwrap(Bundle.main.url(forResource: "Skyline", withExtension: "png")))
        let a = try SurfaceSample.make(image, name: "First")
        let b = try SurfaceSample.make(image, name: "Second")
        var floor = Feature.part(.flooring, level: l)
        floor.finish = b.finish()
        let project = Project(features: [floor], building: Building(levels: [l]), samples: [a, b])
        let scene = try KernelScene.evaluate(project)
        let visit = try WalkSession(project: project, scene: scene, device: VisionDevice())
        var earlier = project
        earlier.features[0].finish = a.finish()
        earlier.samples = [a]
        visit.accept(earlier)
        XCTAssertNoThrow(try visit.reference.validate())
        XCTAssertNil(visit.quote.delta)
        visit.show(true)
        XCTAssertEqual(visit.current.features[0].finish.sampleID, b.id)
        visit.setAlternative(nil)
        XCTAssertNoThrow(try visit.project.validate())
        XCTAssertEqual(visit.project.features[0].finish.sampleID, b.id)
        XCTAssertEqual(visit.quote.delta, 0)
        visit.close()
    }
    @MainActor func testAutomaticPathAndAlternatives() throws {
        let p = try Project.juniper()
        let model = try KernelScene.evaluate(p)
        let visit = try WalkSession(project: p, scene: model, device: VisionDevice())
        let a = visit.motion.pose.position
        XCTAssertEqual(a, Point2(0, -7680))
        let target = Point2(0, -950)
        let route = try visit.plan.route(from: a, to: target)
        visit.motion.follow(route)
        for _ in 0..<430 where !visit.motion.route.isEmpty {
            visit.step(seconds: 1.0 / 60)
            XCTAssertTrue(visit.plan.allows(visit.motion.pose.position))
        }
        XCTAssertLessThan(simd_distance(visit.motion.pose.position, target), 1)
        visit.choose(.furniture)
        visit.apply(.indigo)
        let upholstery = visit.project.features.filter { $0.upholstery == true }
        XCTAssertFalse(upholstery.isEmpty)
        XCTAssertTrue(upholstery.allSatisfy { $0.finish == .indigo })
        let pair = try visit.matchingViews()
        XCTAssertEqual(pair[0].settings.camera, pair[1].settings.camera)
        XCTAssertEqual(pair[0].settings.room?.ceiling, nil)
        visit.close()
    }
    func testAnalyticFacadeAndGlazing() throws {
        let home = try Project.juniper()
        let level = home.building!.levels.first!
        let model = try KernelScene.evaluate(home)
        let items = Ledger(project: home, scene: model)
        XCTAssertEqual(items.lines.first { $0.category == .glazing }?.count, 6)
        XCTAssertEqual(items.lines.first { $0.category == .doorLeaf }?.count, 2)
        var moved = home
        try moved.setElevation(level.id, to: 375)
        for (a, b) in zip(home.features, moved.features) {
            XCTAssertEqual(b.origin.z - a.origin.z, 375, accuracy: 1e-9)
        }
        let station = DrawingPage(kind: .sectionB)
        let lines = try Linework(project: home, scene: model, page: station, token: CancelToken())
        XCTAssertTrue(lines.paths.contains { $0.kind == 2 && lines.catalog[Int($0.body)].operation == .gable })
        XCTAssertTrue(lines.paths.contains { $0.kind == 3 })
    }
    func testSillAndHeadUseRetainedSide() throws {
        let level = Level(name: "L1", elevation: 0)
        var wall = Feature.part(.wall, level: level)
        wall.component?.openings = [Aperture(kind: .window, start: 450, width: 1100, height: 1400, sill: 800)]
        let m = Project(features: [wall], building: Building(levels: [level]))
        let scene = try KernelScene.evaluate(m)
        for (z, n) in [(800.0, 0), (800.1, 1), (2200, 1), (2200.1, 0)] {
            var page = DrawingPage(kind: .floor, level: level)
            page.cut = z
            let lines = try Linework(project: m, scene: scene, page: page, token: CancelToken())
            XCTAssertEqual(lines.openings.count, n)
        }
    }
}
