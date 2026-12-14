import Foundation

enum CADFormat: UInt32, CaseIterable, Identifiable, Sendable {
    case stl, obj, step, ifc
    var usesChords: Bool { self == .stl || self == .obj }
    var id: UInt32 { rawValue }
    var ext: String {
        switch self {
        case .stl: "stl"
        case .obj: "obj"
        case .step: "step"
        case .ifc: "ifc"
        }
    }
    var title: String {
        switch self {
        case .stl: "STL · Binary mesh"
        case .obj: "OBJ · Indexed mesh"
        case .step: "STEP · Planar B-Rep"
        case .ifc: "IFC4 · Building model"
        }
    }
    var notes: String {
        switch self {
        case .stl:
            "Binary triangle surfaces in millimeters. Each body is meshed separately. Bodies that overlap or touch are not fused."
        case .obj:
            "Indexed triangles with independent shading normals. Coordinates are in millimeters. No material library is written."
        case .step:
            "AP214 faceted B-Rep from the original planar boundary. Each body must have a single closed shell. Curved features and enclosed voids are excluded."
        case .ifc:
            "IFC4 geometry, levels, groups, materials, net volumes and rough openings. Excludes prices, drawings, photos and feature history. Check the model in the receiving application."
        }
    }
}
extension KernelScene {
    func export(_ format: CADFormat, ids: Set<PartID>, tolerance: Double, project: Project? = nil) throws -> Data {
        if format == .ifc {
            guard let project else { throw CADFailure("IFC requires the project and its matching geometry.") }
            return try Keystone(project).export(scene: self, ids: ids)
        }
        let mask = bodies.map { UInt8(ids.contains($0.id) ? 1 : 0) }
        var failure = PCError()
        let bytes = mask.withUnsafeBufferPointer {
            pc_export(handle, format.rawValue, tolerance, $0.baseAddress, UInt32($0.count), &failure)
        }
        guard let ptr = bytes.data else {
            let message = withUnsafeBytes(of: failure.message) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            throw CADFailure(message)
        }
        return Data(
            bytesNoCopy: ptr, count: bytes.length,
            deallocator: .custom { pointer, count in
                pc_bytes_free(PCBytes(data: pointer.assumingMemoryBound(to: UInt8.self), length: count))
            })
    }
}

extension Feature {
    static func importPrism(_ data: Data, format: CADFormat, name: String) throws -> Feature {
        try check(format == .step || format == .stl, "Choose a supported STEP or STL prism.")
        try check(data.count <= 16 * 1024 * 1024, "Part imports are limited to 16 MB.")
        var failure = PCError()
        let prism = data.withUnsafeBytes { raw in
            pc_read_prism(raw.bindMemory(to: UInt8.self).baseAddress, UInt32(raw.count), format.rawValue, &failure)
        }
        guard let start = prism.points else {
            throw CADFailure(
                withUnsafeBytes(of: failure.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        defer { pc_profile_free(prism) }
        let profile = UnsafeBufferPointer(start: start, count: prism.count).map(\.value)
        return Feature(
            name: String(name.prefix(170)), operation: .extrude, size: Point3(0, 0, prism.height),
            origin: Point3(0, 0, prism.z), profile: profile)
    }
}
