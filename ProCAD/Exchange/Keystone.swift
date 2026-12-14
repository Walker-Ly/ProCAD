import CryptoKit
import Foundation
import simd

/// Keystone. IFC4 exchange from the exact ProCore snapshot. Sole writer
/// on a detached worker. No viewport triangles enter this file.
final class Keystone {
    private var stream = Data()
    private var serial = 0
    private var context = ""
    private var axes = ""
    private var z = ""
    private var styles = [FinishKey: (material: String, style: String)]()
    private let project: Project
    private let scope: String
    private static let radix = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz_$".utf8)

    init(_ project: Project) {
        self.project = project
        let seed = project.building?.levels.first?.id ?? project.features.first?.id ?? 0
        scope = "ProCAD/Folio/" + String(seed) + "/"
    }
    private func global(_ key: String) -> String {
        // IFC compressed 128-bit identifier. Reserve the four leading zero
        // bits and derive stable identities across edits and re-exports.
        var bytes = [UInt8](SHA256.hash(data: Data((scope + key).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 15) | 0x80
        bytes[8] = (bytes[8] & 63) | 0x80
        var buffer = 0
        var bits = 4
        var output = [UInt8]()
        for byte in bytes {
            buffer = (buffer << 8) | Int(byte)
            bits += 8
            while bits >= 6 {
                bits -= 6
                output.append(Self.radix[(buffer >> bits) & 63])
                buffer &= (1 << bits) - 1
            }
        }
        return "'" + String(decoding: output, as: UTF8.self) + "'"
    }
    private func real(_ x: Double) -> String {
        if x == 0 { return "0." }
        var s = String(x).uppercased()
        if !s.contains(".") { s.insert(".", at: s.firstIndex(of: "E") ?? s.endIndex) }
        return s
    }
    private func string(_ value: String) -> String {
        if value.utf8.allSatisfy({ (32...126).contains($0) && $0 != 92 }) {
            return "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
        }
        return "'\\X2\\" + value.utf16.map { String(format: "%04X", Int($0)) }.joined() + "\\X0\\'"
    }
    private func write(_ s: String) { stream.append(contentsOf: s.utf8) }
    @discardableResult private func record(_ s: String) -> String {
        serial += 1
        let id = "#" + String(serial)
        write(id + "=" + s + ";\n")
        return id
    }
    private func limit() throws {
        try Task.checkCancellation()
        try check(
            stream.count <= 192 * 1024 * 1024 && serial <= 2_500_000, "IFC exceeds the file limit. Export fewer solids."
        )
    }
    private func point(_ p: Point3) -> String {
        record("IFCCARTESIANPOINT((\(real(p.x)),\(real(p.y)),\(real(p.z))))")
    }
    private func direction(_ p: Point3) -> String {
        record("IFCDIRECTION((\(real(p.x)),\(real(p.y)),\(real(p.z))))")
    }
    private func basis(_ p: Point3, yaw: Double = 0) -> String {
        let x = yaw == 0 ? "$" : direction(Point3(cos(yaw), sin(yaw), 0))
        let up = yaw == 0 ? "$" : z
        return record("IFCAXIS2PLACEMENT3D(\(point(p)),\(up),\(x))")
    }
    private func placement(_ parent: String, _ p: Point3, yaw: Double = 0) -> String {
        let a = p == .zero && yaw == 0 ? axes : basis(p, yaw: yaw)
        return record("IFCLOCALPLACEMENT(\(parent),\(a))")
    }
    private func aggregate(_ key: String, _ parent: String, _ children: [String]) {
        if !children.isEmpty {
            record("IFCRELAGGREGATES(\(global("parts/"+key)),$,$,$,\(parent),(\(children.joined(separator:","))))")
        }
    }
    private func productShape(_ body: String, _ type: String) -> String {
        let shape = record("IFCSHAPEREPRESENTATION(\(context),'Body','\(type)',(\(body)))")
        return record("IFCPRODUCTDEFINITIONSHAPE($,$,(\(shape)))")
    }
    private func extrusion(_ profile: String, _ height: Double, at base: Point3 = .zero) -> String {
        let pose = base == .zero ? axes : basis(base)
        return record("IFCEXTRUDEDAREASOLID(\(profile),\(pose),\(z),\(real(height)))")
    }
    private func prism(_ size: Point3, radius: Double? = nil) -> String {
        let profile: String
        if let radius {
            profile = record(
                "IFCROUNDEDRECTANGLEPROFILEDEF(.AREA.,$,$,\(real(size.x)),\(real(size.y)),\(real(radius)))")
        } else {
            profile = record("IFCRECTANGLEPROFILEDEF(.AREA.,$,$,\(real(size.x)),\(real(size.y)))")
        }
        return extrusion(profile, size.z)
    }
    private func faceted(_ shape: PCDefinition, at offset: Point3) throws -> String {
        try check(
            shape.shellCount == 1, "IFC faceted export needs one closed shell per body. Separate disconnected solids.")
        guard let v = shape.vertices, let e = shape.edges, let f = shape.faces else {
            throw CADFailure("Missing exact boundary.")
        }
        var vertices = [String]()
        var faces = [String]()
        for i in 0..<Int(shape.vertexCount) {
            if i.isMultiple(of: 512) { try limit() }
            vertices.append(point(v[i].value - offset))
        }
        for i in 0..<Int(shape.faceCount) {
            if i.isMultiple(of: 512) { try limit() }
            let face = f[i]
            var loop = [String]()
            loop.reserveCapacity(Int(face.count))
            var j = face.first
            for _ in 0..<face.count {
                guard j < shape.edgeCount, e[Int(j)].start < shape.vertexCount else {
                    throw CADFailure("Invalid boundary indices.")
                }
                let edge = e[Int(j)]
                loop.append(vertices[Int(edge.start)])
                j = edge.next
            }
            try check(j == face.first && loop.count >= 3, "An IFC face loop is open.")
            let wire = record("IFCPOLYLOOP((\(loop.joined(separator:","))))")
            let border = record("IFCFACEOUTERBOUND(\(wire),.T.)")
            faces.append(record("IFCFACE((\(border)))"))
        }
        let shell = record("IFCCLOSEDSHELL((\(faces.joined(separator:","))))")
        return record("IFCFACETEDBREP(\(shell))")
    }
    private func revolution(_ shape: PCDefinition) throws -> String {
        let profile = UnsafeBufferPointer(start: shape.profile, count: Int(shape.profileCount)).map(\.value)
        try check(profile.count >= 3, "A valid meridian is required.")
        // Use an analytic circular extrusion for concentric, constant radii.
        let radii = Set(profile.map(\.x))
        let levels = Set(profile.map(\.y))
        if radii.count == 2 && levels.count == 2 && profile.count == 4 {
            let outer = radii.max()!
            let inner = radii.min()!
            let disk =
                inner > 0
                ? record("IFCCIRCLEHOLLOWPROFILEDEF(.AREA.,$,$,\(real(outer)),\(real(outer-inner)))")
                : record("IFCCIRCLEPROFILEDEF(.AREA.,$,$,\(real(outer)))")
            return extrusion(disk, levels.max()! - levels.min()!, at: Point3(0, 0, levels.min()!))
        }
        var points = profile.map { record("IFCCARTESIANPOINT((\(real($0.x)),\(real($0.y))))") }
        points.append(points[0])
        let wire = record("IFCPOLYLINE((\(points.joined(separator:","))))")
        let area = record("IFCARBITRARYCLOSEDPROFILEDEF(.AREA.,$,\(wire))")
        // Profile X is radial, Y is axial. Local +Y maps to world +Z.
        let zero = point(.zero)
        let pose = record("IFCAXIS2PLACEMENT3D(\(zero),\(direction(Point3(0,-1,0))),\(direction(Point3(1,0,0))))")
        let axis = record("IFCAXIS1PLACEMENT(\(zero),\(direction(Point3(0,1,0))))")
        return record("IFCREVOLVEDAREASOLID(\(area),\(pose),\(axis),\(real(2 * .pi)))")
    }

    private struct Item {
        let origin: Point3
        let rotation: Double
        let solid: String
        let type: String
    }
    private func geometry(_ shape: PCDefinition, _ feature: Feature, _ body: PCBody) throws -> Item {
        let lo = body.minPoint.value
        let hi = body.maxPoint.value
        switch shape.kind {
        case 0:
            if feature.operation == .wall || feature.operation == .block {
                return Item(
                    origin: feature.origin, rotation: feature.radians, solid: prism(feature.size * feature.scale),
                    type: "SweptSolid")
            }
            let center = body.origin.value
            return Item(origin: center, rotation: 0, solid: try faceted(shape, at: center), type: "Brep")
        case 1:
            return Item(origin: shape.origin.value, rotation: 0, solid: try revolution(shape), type: "SweptSolid")
        case 2:
            return Item(
                origin: shape.origin.value, rotation: shape.angle, solid: prism(shape.size.value, radius: shape.radius),
                type: "SweptSolid")
        case 3:
            let base = Point3((hi.x + lo.x) * 0.5, (hi.y + lo.y) * 0.5, lo.z)
            let stock = prism(hi - lo)
            let disk = record("IFCCIRCLEPROFILEDEF(.AREA.,$,$,\(real(shape.radius)))")
            let opening = extrusion(disk, shape.size.z, at: shape.origin.value - base)
            let result = record("IFCBOOLEANRESULT(.DIFFERENCE.,\(stock),\(opening))")
            return Item(origin: base, rotation: 0, solid: result, type: "CSG")
        default: throw CADFailure("Unsupported IFC solid definition.")
        }
    }

    private func describe(_ feature: Feature) -> (String, String) {
        switch feature.component?.category {
        case .wall, .gableEnd, .retainingWall: return ("IFCWALL", ".NOTDEFINED.")
        case .glazing: return ("IFCPLATE", ".SHEET.")
        case .doorLeaf: return ("IFCDOOR", "\(real(feature.size.z)),\(real(feature.size.x)),.DOOR.,.NOTDEFINED.,$")
        case .gableRoof: return ("IFCROOF", ".GABLE_ROOF.")
        case .shedRoof: return ("IFCROOF", ".SHED_ROOF.")
        case .deck, .paving: return ("IFCSLAB", ".FLOOR.")
        case .slab: return ("IFCSLAB", ".BASESLAB.")
        case .footing: return ("IFCFOOTING", ".PAD_FOOTING.")
        case .column: return ("IFCCOLUMN", ".COLUMN.")
        case .beam, .girder, .joist: return ("IFCBEAM", ".BEAM.")
        case .stud: return ("IFCMEMBER", ".STUD.")
        case .crown: return ("IFCCOVERING", ".MOLDING.")
        case .flooring: return ("IFCCOVERING", ".FLOORING.")
        case .cladding, .backsplash: return ("IFCCOVERING", ".CLADDING.")
        case .baseboard: return ("IFCCOVERING", ".SKIRTINGBOARD.")
        case .ceiling, .soffit: return ("IFCCOVERING", ".CEILING.")
        case .furniture, .cabinet: return ("IFCFURNITURE", ".NOTDEFINED.")
        case .terrain: return ("IFCGEOGRAPHICELEMENT", ".TERRAIN.")
        case .tree, .shrub, .hedge, .bed, .lawn: return ("IFCGEOGRAPHICELEMENT", ".USERDEFINED.")
        default: return ("IFCBUILDINGELEMENTPROXY", ".NOTDEFINED.")
        }
    }
    private func assign(_ feature: Feature, body: PCBody, element: String, solid: String) {
        let value = feature.finish
        let key = FinishKey(feature.component?.category ?? .hardware, value)
        let name = string(value.name)
        let id = String(feature.id)
        if styles[key] == nil {
            let rgb = value.rgb
            let colour = record("IFCCOLOURRGB($,\(real(Double(rgb.x))),\(real(Double(rgb.y))),\(real(Double(rgb.z))))")
            let shading = record("IFCSURFACESTYLESHADING(\(colour),\(value.pattern == .glass ? "0.85":"0."))")
            let style = record("IFCSURFACESTYLE(\(name),.BOTH.,(\(shading)))")
            let material = record("IFCMATERIAL(\(name),$,$)")
            styles[key] = (material, style)
        }
        let material = styles[key]!
        record("IFCSTYLEDITEM(\(solid),(\(material.style)),$)")
        record("IFCRELASSOCIATESMATERIAL(\(global("material/"+id)),$,$,$,(\(element)),\(material.material))")
        let volume = record("IFCQUANTITYVOLUME('NetVolume',$,$,\(real(body.volume/1e9)),$)")
        let area = record("IFCQUANTITYAREA('SurfaceArea',$,$,\(real(body.area/1e6)),$)")
        let quantity = record(
            "IFCELEMENTQUANTITY(\(global("quantities/"+id)),$,'ProCoreGeometry',$,$,(\(volume),\(area)))")
        record("IFCRELDEFINESBYPROPERTIES(\(global("values/"+id)),$,$,$,(\(element)),\(quantity))")
    }
    private func voids(_ feature: Feature, element: String, local: String) {
        for (i, o) in (feature.component?.openings ?? []).enumerated() {
            let key = String(feature.id) + "/" + o.id.uuidString
            let origin = Point3(o.start + o.width * 0.5 - feature.size.x * 0.5, 0, o.sill)
            let p = placement(local, origin)
            let volume = prism(Point3(o.width, feature.size.y, o.height))
            let representation = productShape(volume, "SweptSolid")
            let label = string(o.kind.rawValue + " " + String(i + 1))
            let opening = record(
                "IFCOPENINGELEMENT(\(global("hole/"+key)),$,\(label),$,$,\(p),\(representation),$,.OPENING.)")
            record("IFCRELVOIDSELEMENT(\(global("void/"+key)),$,$,$,\(element),\(opening))")
        }
    }

    func export(scene: KernelScene, ids: Set<PartID>) throws -> Data {
        try project.validate()
        try check(
            serial == 0 && !ids.isEmpty && scene.bodies.count == project.features.count
                && zip(scene.bodies, project.features).allSatisfy { $0.id == $1.id },
            "Select parts from the current model.")
        let checked = try KernelScene.evaluate(project, prior: scene)
        try check(checked.view.rebuilt == 0, "The IFC project no longer matches the model. Regenerate before export.")
        var error = PCError()
        let batch = pc_definitions(scene.handle, &error)
        defer { withExtendedLifetime(scene) { pc_definitions_free(batch) } }
        guard let items = batch.items, batch.count == project.features.count else {
            throw CADFailure("Could not read ProCore boundary definitions.")
        }
        let date = ISO8601DateFormatter().string(from: Date())
        write("ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION(('ProCAD model exchange'),'2;1');\n")
        write("FILE_NAME('ProCAD.ifc','\(date)',(''),(''),'ProCAD Keystone','ProCAD','');\n")
        write("FILE_SCHEMA(('IFC4'));\nENDSEC;\nDATA;\n")
        z = direction(Point3(0, 0, 1))
        axes = basis(.zero)
        let mm = record("IFCSIUNIT(*,.LENGTHUNIT.,.MILLI.,.METRE.)")
        let m2 = record("IFCSIUNIT(*,.AREAUNIT.,$,.SQUARE_METRE.)")
        let m3 = record("IFCSIUNIT(*,.VOLUMEUNIT.,$,.CUBIC_METRE.)")
        let angle = record("IFCSIUNIT(*,.PLANEANGLEUNIT.,$,.RADIAN.)")
        let units = record("IFCUNITASSIGNMENT((\(mm),\(m2),\(m3),\(angle)))")
        context = record("IFCGEOMETRICREPRESENTATIONCONTEXT($,'Model',3,1.E-7,\(axes),$)")
        let title = string(project.name)
        let root = record("IFCPROJECT(\(global("project")),$,\(title),$,$,$,$,(\(context)),\(units))")
        let siteFrame = placement("$", .zero)
        let site = record("IFCSITE(\(global("site")),$,'Site',$,$,\(siteFrame),$,$,.ELEMENT.,$,$,$,$,$)")
        let buildingFrame = placement(siteFrame, .zero)
        let building = record("IFCBUILDING(\(global("building")),$,\(title),$,$,\(buildingFrame),$,$,.ELEMENT.,$,$,$)")
        aggregate("project", root, [site])
        aggregate("site", site, [building])
        let actual = project.building?.levels ?? []
        let levels = actual.isEmpty ? [Level(id: 0, name: "Model", elevation: 0)] : actual
        var floors = [PartID: (entity: String, pose: String, level: Level)]()
        let selection = project.features.enumerated().filter { ids.contains($0.element.id) }
        try check(selection.count == ids.count, "The IFC selection includes an unknown feature.")
        let levelIDs = Set(selection.map { $0.element.levelID ?? levels[0].id })
        var storyRefs = [String]()
        for level in levels where levelIDs.contains(level.id) {
            let p = placement(buildingFrame, Point3(0, 0, level.elevation))
            let ref = record(
                "IFCBUILDINGSTOREY(\(global("storey/"+String(level.id))),$,\(string(level.name)),$,$,\(p),$,$,.ELEMENT.,\(real(level.elevation)))"
            )
            storyRefs.append(ref)
            floors[level.id] = (ref, p, level)
        }
        aggregate("building", building, storyRefs)
        var children = [PartID: [String]]()
        var groups = [PartID: [String]]()
        for (i, f) in selection {
            try limit()
            guard let level = floors[f.levelID ?? levels[0].id] else { throw CADFailure("Missing IFC level.") }
            let body = scene.bodies[i]
            let item: Item
            do { item = try geometry(items[i], f, body) } catch {
                throw CADFailure(f.name + " · " + error.localizedDescription)
            }
            var origin = item.origin
            origin.z -= level.level.elevation
            let p = placement(level.pose, origin, yaw: item.rotation)
            let shape = productShape(item.solid, item.type)
            let type = describe(f)
            let role = string(f.component?.category.rawValue ?? f.operation.title)
            let id = String(f.id)
            let element = record(
                "\(type.0)(\(global("element/"+id)),$,\(string(f.name)),$,\(role),\(p),\(shape),'\(id)',\(type.1))")
            children[level.level.id, default: []].append(element)
            if let group = f.group { groups[group, default: []].append(element) }
            assign(f, body: body, element: element, solid: item.solid)
            voids(f, element: element, local: p)
        }
        for level in levels {
            guard let content = children[level.id], let floor = floors[level.id] else { continue }
            record(
                "IFCRELCONTAINEDINSPATIALSTRUCTURE(\(global("members/"+String(level.id))),$,$,$,(\(content.joined(separator:","))),\(floor.entity))"
            )
        }
        for group in project.groups {
            guard let members = groups[group.id] else { continue }
            let id = String(group.id)
            let ref = record("IFCGROUP(\(global("group/"+id)),$,\(string(group.name)),$,$)")
            record("IFCRELASSIGNSTOGROUP(\(global("assign/"+id)),$,$,$,(\(members.joined(separator:","))),$,\(ref))")
        }
        write("ENDSEC;\nEND-ISO-10303-21;\n")
        try limit()
        return stream
    }
}
