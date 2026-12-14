import XCTest

@testable import ProCAD

final class ProCADTests: XCTestCase {
    func testApplicationResources() throws {
        let demo = try XCTUnwrap(Bundle.main.url(forResource: "Studio", withExtension: "dxf"))
        XCTAssertEqual(try PlanDrawing.read(url: demo).segments.count, 17)
        let example = try Project.studioTakeoff()
        XCTAssertEqual(example.sheets.pages.first?.items.count, 5)
        XCTAssertEqual(example.sheets.pages.first?.pricedSubtotal, Decimal(string: "1339.45"))
        let vision = try VisionDevice()
        XCTAssertGreaterThan(vision.atlas.width, 512)
        XCTAssertGreaterThan(vision.garden.width, 1024)
        XCTAssertGreaterThan(vision.grounds.width, 1024)
        XCTAssertNotNil(Bundle.main.url(forResource: "Radiance.metal", withExtension: "txt"))
        XCTAssertNotNil(Bundle.main.url(forResource: "ProCAD", withExtension: "icns"))
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleIconName") as? String, "ProCAD")
        let opening = try SkylineResources()
        XCTAssertEqual(opening.photograph.width, 1254)
        XCTAssertGreaterThan(opening.count, 900)
        XCTAssertEqual(Bundle.main.object(forInfoDictionaryKey: "CFBundleIdentifier") as? String, "Walker-Lee.ProCAD")
    }

    func testConfigurationRoundTrip() throws {
        let kitchen = try Project.showroom()
        let saved = try Folio.encode(kitchen)
        let restored = try Folio.decode(saved)
        XCTAssertEqual(restored, kitchen)
        let original = try KernelScene.evaluate(restored)
        let option = try XCTUnwrap(restored.looks?.last)
        let styled = option.apply(to: restored)
        let updated = try KernelScene.evaluate(styled, prior: original)
        XCTAssertNotEqual(styled, restored)
        XCTAssertEqual(updated.view.rebuilt, 0)
        XCTAssertEqual(updated.bodies.count, original.bodies.count)
    }
    func testInvalidEditLeavesOriginalUsable() throws {
        var value = Project.bearing
        let scene = try KernelScene.evaluate(value)
        let part = try XCTUnwrap(value.features.first)
        let volume = try XCTUnwrap(scene.body(part.id)).volume
        value.features[0].parameter = 1e5
        XCTAssertThrowsError(try KernelScene.evaluate(value, prior: scene))
        XCTAssertEqual(scene.body(part.id)?.volume, volume)
        var bytes = try Folio.encode(Project.bearing)
        bytes[bytes.endIndex - 1] ^= 1
        XCTAssertThrowsError(try Folio.decode(bytes))
    }
    func testRoomBoundariesAndOpenings() throws {
        let study = Project.courtyard
        let scene = try KernelScene.evaluate(study)
        let level = try XCTUnwrap(study.building?.levels.first)
        let rooms = try Enclosures(study, scene: scene, level: level)
        XCTAssertEqual(rooms.rooms.count, 4)
        XCTAssertEqual(OpeningSchedule(study).entries.count, 13)
        XCTAssertTrue(try Coordination(study, scene: scene, token: CancelToken()).collisions.isEmpty)
        let page = DrawingPage(kind: .floor, level: level)
        let token = CancelToken()
        let model = try Linework(project: study, scene: scene, page: page, token: token)
        let plate = Bluebook(study, model: model, page: page, book: study.sheets)
        XCTAssertTrue(
            try Bluebook.pdf(study, scene: scene, book: study.sheets, pages: [page], token: token).starts(
                with: Data("%PDF".utf8)))
        XCTAssertEqual(try DXF.decode(plate.outlines(), name: "Outlines").mmPerUnit, 1)
    }
    func testMaterialCutAccounting() throws {
        let study = try Project.showroom()
        let layout = try CutPlan(project: study, settings: CutSettings())
        XCTAssertGreaterThan(layout.count, 100)
        XCTAssertGreaterThan(layout.oversized.count, 0)
        for sheet in layout.sheets {
            XCTAssertLessThanOrEqual(sheet.yield, 1.0)
            XCTAssertEqual(Set(sheet.cuts.map { $0.piece.key }).count, 1)
        }
    }
    func testPlanarImports() throws {
        let value = Project(features: [.make(.chamfer)])
        let scene = try KernelScene.evaluate(value)
        for kind in [CADFormat.step, .stl] {
            let bytes = try scene.export(kind, ids: [value.features[0].id], tolerance: 0.02)
            let loaded = try Feature.importPrism(bytes, format: kind, name: "Rebuilt")
            let rebuilt = try KernelScene.evaluate(Project(features: [loaded]))
            XCTAssertEqual(rebuilt.bodies[0].volume, scene.bodies[0].volume, accuracy: 1e-8)
        }
    }
    func testBoreHistoryAndSolidUnits() throws {
        let stock = Feature.make(.block)
        var cutter = Feature.make(.cylinder)
        cutter.size = Point3(4, 4, 25)
        let result = Feature(name: "Bore", operation: .cut, left: stock.id, right: cutter.id)
        var model = Project(features: [stock, cutter, result])
        let before = try KernelScene.evaluate(model)
        let volume = before.bodies[0].volume - .pi * 16 * stock.size.z
        XCTAssertEqual(before.bodies[2].volume, volume, accuracy: 1e-6)
        XCTAssertEqual(before.bodies[0].orthogonal, 1)
        XCTAssertEqual(before.bodies[1].rotational, 1)
        model.features[1].size.x = 3
        let after = try KernelScene.evaluate(model, prior: before)
        XCTAssertEqual(after.view.rebuilt, 2)
        XCTAssertGreaterThan(after.bodies[2].volume, before.bodies[2].volume)
    }

    func testImportedPlanWalkAndConfigurations() throws {
        let lines = [
            PlanSegment(a: Point2(0, 0), b: Point2(4000, 0)),
            PlanSegment(a: Point2(0, 0), b: Point2(0, 5000)),
            PlanSegment(a: Point2(0, 5000), b: Point2(4000, 5000)),
            PlanSegment(a: Point2(4000, 5000), b: Point2(4000, 0)),
        ]
        let plan = PlanDrawing(name: "Plan", segments: lines, minimum: .zero, maximum: Point2(4000, 5000), mmPerUnit: 1)
        let project = try plan.model(from: lines, scale: 1, height: 2700, thickness: 120, slab: true, options: true)
        let scene = try KernelScene.evaluate(project)
        let level = try XCTUnwrap(WalkPlan.levels(in: project).first)
        let map = try WalkPlan(project: project, scene: scene, level: level)
        let pose = try map.start()
        XCTAssertTrue(map.allows(pose.position))
        XCTAssertTrue(map.allows(map.move(from: pose.position, by: Point2(10000, 0))))
        let option = try XCTUnwrap(project.looks?.last).apply(to: project)
        let change = FinishComparison(a: project, b: option, scene: scene)
        XCTAssertTrue(change.usesSlab)
        XCTAssertGreaterThan(change.exampleCount, 0)
        XCTAssertNotEqual(try XCTUnwrap(change.delta), 0)
        XCTAssertEqual(try KernelScene.evaluate(option, prior: scene).view.rebuilt, 0)
    }
    func testFinishMissingRatesAndForecast() throws {
        let level = Level(name: "Lobby", elevation: 0)
        var floor = Feature.part(.flooring, level: level)
        floor.size = Point3(4500, 3000, 18)
        let project = Project(features: [floor], building: Building(levels: [level]))
        let scene = try KernelScene.evaluate(project)
        var alt = project.styled([.flooring: .parquet])
        alt.finishBook.examples = false
        XCTAssertNil(FinishComparison(a: project, b: alt, scene: scene).delta)
        try alt.finishBook.set(
            FinishRate(key: FinishKey(.flooring, .oakBoards), units: .metric, price: 32, allowance: 10))
        try alt.finishBook.set(
            FinishRate(key: FinishKey(.flooring, .parquet), units: .metric, price: 52, allowance: 10))
        let cap = try Folio.decode(Folio.encode(alt))
        let report = FinishComparison(a: project, b: cap, scene: scene)
        XCTAssertEqual(report.delta, 297)
        let forecast = try XCTUnwrap(SwatchForecast(report, project: cap, scene: scene, ids: [0]))
        XCTAssertEqual(forecast.delta(applying: .oakBoards), 0)
        XCTAssertNil(forecast.delta(applying: .calacatta))
    }
    @MainActor func testWalkUndoAndStation() throws {
        let original = try Project.showroom()
        let model = try KernelScene.evaluate(original)
        let document = ProDocument()
        let studio = Studio()
        studio.document = document
        studio.start(original, loaded: model)
        studio.device = try VisionDevice()
        studio.beginWalk()
        let walk = try XCTUnwrap(studio.walk)
        let start = walk.motion.pose
        try walk.saveStation("Start")
        let station = try XCTUnwrap(studio.project.stations?.first)
        walk.look(dx: 50, dy: 15)
        walk.visit(station)
        XCTAssertEqual(start, walk.motion.pose)
        let changes = try XCTUnwrap(document.undoManager)
        changes.beginUndoGrouping()
        walk.choose(.counter)
        walk.apply(.soapstone)
        changes.endUndoGrouping()
        XCTAssertGreaterThan(try XCTUnwrap(walk.quote.delta), 0)
        XCTAssertTrue(studio.scene === model)
        walk.show(true)
        XCTAssertEqual(walk.motion.pose, start)
        walk.show(false)
        changes.undo()
        XCTAssertEqual(studio.project.features, original.features)
        XCTAssertEqual(walk.quote.delta, 0)
        walk.close()
        XCTAssertNil(studio.walk)
        studio.close()
        document.close()
    }

    @MainActor func testAppKitDocumentRegistration() throws {
        let type: AnyClass? = NSDocumentController.shared.documentClass(forType: Folio.typeID)
        XCTAssertTrue(type == ProDocument.self)
        let doc = try NSDocumentController.shared.makeUntitledDocument(ofType: Folio.typeID)
        XCTAssertTrue(doc is ProDocument)
        doc.close()
    }
}
