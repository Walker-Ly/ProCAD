import AppKit
import XCTest

@testable import ProCAD

final class FolioOpeningTests: XCTestCase {
    @MainActor func testControllerOpensAndRestoresSavedDocument() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".procad")
        let model = try Project.juniper()
        try Folio.encode(model).write(to: url, options: .atomic)
        defer { try? FileManager.default.removeItem(at: url) }
        let controller = NSDocumentController.shared
        XCTAssertTrue(ProDocument.canConcurrentlyReadDocuments(ofType: Folio.typeID))
        let (first, already) = try await controller.openDocument(withContentsOf: url, display: false)
        XCTAssertFalse(already)
        try verify(first, model: model)
        let (restored, prior) = try await controller.reopenDocument(for: url, withContentsOf: url, display: false)
        XCTAssertFalse(prior)
        try verify(restored, model: model)
    }
    @MainActor private func verify(_ document: NSDocument, model: Project) throws {
        defer { document.close() }
        let value = try XCTUnwrap(document as? ProDocument)
        value.makeWindowControllers()
        let workspace = try XCTUnwrap(value.studio)
        XCTAssertEqual(workspace.project, model)
        XCTAssertEqual(workspace.scene?.bodies.count, model.features.count)
        XCTAssertFalse(workspace.busy)
        XCTAssertNil(workspace.problem)
        XCTAssertFalse(value.isDocumentEdited)
    }

    @concurrent nonisolated private static func load(_ bytes: Data) async throws -> sending ProDocument {
        let doc = ProDocument()
        try doc.read(from: bytes, ofType: Folio.typeID)
        return doc
    }
    @MainActor func testBackgroundInitializationAndInvalidRead() async throws {
        let bytes = try Folio.encode(Project.bearing)
        let doc = try await Self.load(bytes)
        defer { doc.close() }
        doc.makeWindowControllers()
        let studio = try XCTUnwrap(doc.studio)
        let prior = try XCTUnwrap(studio.scene)
        XCTAssertThrowsError(try doc.read(from: Data(bytes.dropLast()), ofType: Folio.typeID))
        XCTAssertTrue(studio.scene === prior)
        XCTAssertEqual(studio.project.features.count, 14)
    }
}
