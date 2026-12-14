import CryptoKit
import Foundation

enum Folio {
    static let maxBytes = 64 * 1024 * 1024
    static let typeID = "com.walker-lee.procad.model"

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func encode(_ project: Project) throws -> Data {
        try project.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = try encoder.encode(project)
        var bytes = Data("ProCAD 1 \(digest(json))\n".utf8)
        try check(json.count + bytes.count <= maxBytes, "Document exceeds the 64 MB file limit.")
        bytes.append(json)
        return bytes
    }

    static func decode(_ data: Data) throws -> Project {
        try check(data.count <= maxBytes, "File exceeds the 64 MB model limit.")
        guard let newline = data.prefix(96).firstIndex(of: 10) else { throw CADFailure("Missing ProCAD file header.") }
        let header = String(decoding: data[..<newline], as: UTF8.self).split(separator: " ")
        try check(header.count == 3 && header[0] == "ProCAD", "Unrecognized document format.")
        try check(header[1] == "1", "This version of ProCAD cannot open that model version.")
        let payload = data[data.index(after: newline)...]
        try check(header[2] == digest(payload), "Checksum mismatch. The document may be damaged. Try a recovery copy.")
        let project: Project
        do { project = try JSONDecoder().decode(Project.self, from: payload) } catch {
            throw CADFailure("The saved feature history cannot be decoded.")
        }
        try project.validate()
        for sample in project.samples ?? [] { try sample.validate() }
        return project
    }

    static func read(_ url: URL, limit: Int = maxBytes) throws -> Data {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
        try check((size ?? 0) <= limit, "This file is too large.")
        let data = try Data(contentsOf: url)
        try check(data.count <= limit, "This file is too large.")
        return data
    }
}

/// Serialized writes prevent an older checkpoint from replacing a newer one.
/// A clean document close removes just its own checkpoint, in queue order.
final class Recovery: Sendable {
    static let shared = Recovery()
    private let directory: URL
    private let queue = DispatchQueue(label: "com.walker-lee.procad.folio", qos: .utility)
    init(directory: URL? = nil) {
        self.directory =
            directory ?? URL.applicationSupportDirectory.appending(path: "ProCAD/Recovery", directoryHint: .isDirectory)
    }
    func location(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("procad")
    }
    func checkpoint(_ project: Project, id: UUID, report: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Folio.encode(project).write(to: location(id), options: .atomic)
            } catch { report("Could not save a recovery copy. \(error.localizedDescription)") }
        }
    }
    func discard(_ id: UUID) throws {
        try queue.sync {
            let file = location(id)
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
        }
    }
    func list() throws -> [URL] {
        try queue.sync {
            guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
            return try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
            )
            .filter {
                $0.pathExtension == "procad" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
            }
            .sorted { $0.modificationTime > $1.modificationTime }
        }
    }
}
extension URL {
    var modificationTime: Date {
        (try? resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }
}
