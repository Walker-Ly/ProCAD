import XCTest

@testable import ProCAD

final class PlanTakeoffTests: XCTestCase {
    func testTracedAreaBecomesAValidFinishWithoutPricingTwice() throws {
        let source = try XCTUnwrap(Bundle.main.url(forResource: "Studio", withExtension: "dxf"))
        var model = try PlanDrawing.read(url: source).referenceModel(scale: 1)
        let level = try XCTUnwrap(model.building?.levels.first)
        var floor = model.sheets.page(.floor, level: level)
        let region = try MeasuredPath(.region, [.zero, Point2(3000, 0), Point2(3000, 4000)])
        let mark = TallyItem(name: "Tile", path: region, allowance: 10, rate: 35)
        floor.tally = [mark]
        model.drawings?.save(floor)
        XCTAssertEqual(floor.pricedSubtotal, 231)
        let next = try TraceBuild(.part(.flooring)).applying(mark, on: floor, level: level, in: model)
        let scene = try KernelScene.evaluate(next)
        let body = try XCTUnwrap(scene.bodies.first)
        XCTAssertEqual(body.volume, 90_000_000, accuracy: 0.0001)
        XCTAssertEqual(Ledger(project: next, scene: scene).missing, 1)
        let read = try Folio.decode(Folio.encode(next))
        let item = try XCTUnwrap(read.sheets.page(.floor, level: level).items.first)
        XCTAssertEqual(item.existingParts(in: read).first?.id, body.id)
        XCTAssertEqual(item.amount, mark.amount)
    }

    func testMeasurementRejectsAmbiguousGeometry() {
        XCTAssertThrowsError(try MeasuredPath(.region, [.zero, Point2(1000, 1000), Point2(0, 1000), Point2(1000, 0)]))
        XCTAssertThrowsError(try MeasuredPath(.count, [Point2(5, 5), .zero, Point2(5, 5)]))
        XCTAssertThrowsError(try MeasuredPath(.run, [.zero, Point2(0, 1e-10)]))
    }

    func testMixedUnitsAndZeroRateRemainDistinctFromUnpriced() throws {
        let path = try MeasuredPath(.run, [.zero, Point2(0, 3048)])
        let paid = TallyItem(name: "Trim", path: path, rate: 3.25, quotedIn: .imperial)
        let noCharge = TallyItem(name: "Included", path: path, rate: 0)
        let unknown = TallyItem(name: "Pending", path: path)
        XCTAssertEqual(paid.net(.metric), 3.048, accuracy: 1e-12)
        XCTAssertEqual(paid.net(.imperial), 10, accuracy: 1e-12)
        XCTAssertEqual(paid.amount, Decimal(string: "32.50"))
        XCTAssertEqual(noCharge.amount, 0)
        XCTAssertNil(unknown.amount)
        var page = DrawingPage(kind: .floor)
        page.tally = [paid, noCharge, unknown]
        XCTAssertEqual(page.unpriced, 1)
        XCTAssertEqual(page.pricedSubtotal, paid.amount)
    }
}
