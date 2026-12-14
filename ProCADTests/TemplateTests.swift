import XCTest

@testable import ProCAD

final class TemplateTests: XCTestCase {
    func testTemplateContentsAndSerialization() throws {
        let cases: [(ProjectTemplate, WorkspaceMode, Int)] = [
            (.blueprint, .drawings, 0), (.interior, .interiors, 4), (.exterior, .exterior, 11),
            (.landscape, .landscape, 1), (.mechanical, .design, 1),
        ]
        XCTAssertEqual(cases.map(\.0), ProjectTemplate.allCases)
        for (type, workspace, count) in cases {
            let p = try type.makeProject(name: "  First project  ", units: .imperial)
            XCTAssertEqual(p.name, "First project")
            XCTAssertEqual(p.units, type == .mechanical ? .metric : .imperial)
            XCTAssertEqual(WorkspaceMode(template: type), workspace)
            XCTAssertEqual(p.features.count, count)
            let scene = try KernelScene.evaluate(p)
            XCTAssertEqual(scene.bodies.count, count)
            XCTAssertEqual(try Folio.decode(Folio.encode(p)), p)
            XCTAssertTrue(scene.bodies.allSatisfy { $0.volume > 0 && $0.volume.isFinite })
            let second = try type.makeProject()
            XCTAssertTrue(Set(p.features.map(\.id)).isDisjoint(with: second.features.map(\.id)))
            let empty = try type.makeProject(includeStarter: false)
            XCTAssertTrue(empty.features.isEmpty && empty.groups.isEmpty)
            XCTAssertEqual(empty.name, type.defaultName)
            XCTAssertEqual(try Folio.decode(Folio.encode(empty)), empty)
        }
    }

    func testTemplateDetails() throws {
        let exterior = try ProjectTemplate.exterior.makeProject()
        XCTAssertEqual(exterior.features.filter { $0.mount != nil }.count, 3)
        XCTAssertEqual(exterior.features.filter { $0.component?.category == .gableRoof }.count, 1)
        let interior = try ProjectTemplate.interior.makeProject()
        XCTAssertEqual(interior.features.filter { $0.component?.category == .flooring }.count, 1)
        let terrain = try XCTUnwrap(try ProjectTemplate.landscape.makeProject().features.first?.grade)
        XCTAssertEqual(terrain.elevations.count, 25)
        XCTAssertTrue(terrain.elevations.allSatisfy { $0 == .zero })
        XCTAssertThrowsError(try ProjectTemplate.mechanical.makeProject(name: String(repeating: "a", count: 257)))
    }
}
