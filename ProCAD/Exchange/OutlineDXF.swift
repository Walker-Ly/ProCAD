import Foundation
import simd

extension Bluebook {
    /// Orthographic coordinates in millimetres, with explicit layers for
    /// editable drafting primitives. Reference scans, prices and paper-space
    /// notes, dimensions, hatches and symbols never enter the DXF.
    func outlines(includeDraft: Bool = false) throws -> Data {
        try page.validate()
        var text = ""
        var layers: Set<String> = ["0"]
        var count = 0
        func handle(_ number: Int) -> String { String(number, radix: 16, uppercase: true) }
        func start(_ type: String, _ subclass: String, _ layer: String) throws {
            count += 1
            try check(count <= 360_000, "DXF linework exceeds the entity limit. Export fewer layers.")
            if count.isMultiple(of: 512) { try Task.checkCancellation() }
            layers.insert(layer)
            text += "  0\n\(type)\n  5\n\(handle(0x1000 + count))\n100\nAcDbEntity\n  8\n\(layer)\n100\n\(subclass)\n"
        }
        func polyline(_ vertices: [Point2], closed: Bool, layer: String) throws {
            try start("LWPOLYLINE", "AcDbPolyline", layer)
            text += " 90\n\(vertices.count)\n 70\n\(closed ? 1:0)\n"
            for v in vertices { text += " 10\n\(v.x)\n 20\n\(v.y)\n" }
        }
        func position(_ p: Point2) { text += " 10\n\(p.x)\n 20\n\(p.y)\n 30\n0.0\n" }
        let flip = page.kind == .ceiling
        for path in model.paths where path.kind == 1 || path.kind == 3 {
            if model.layers[Int(path.body)] == .terrain && (page.kind == .site || page.kind == .grading) { continue }
            let vertices = model.vertices(path).map { Point2($0.x, flip ? -$0.y : $0.y) }
            try polyline(vertices, closed: false, layer: path.kind == 3 ? "A-CUT" : model.layers[Int(path.body)].dxf)
        }
        for item in model.grades {
            try polyline(item.feature.footprint(), closed: true, layer: "C-TOPO-BNDY")
            for line in item.study.contours {
                try polyline([line.a, line.b], closed: false, layer: "C-TOPO")
            }
        }
        for f in model.plants {
            try polyline(f.planOutline(), closed: true, layer: SheetLayer.plants.dxf)
        }
        if includeDraft && !page.hidden.contains(.marks) {
            for mark in page.annotations where [.line, .circle, .rectangle, .area].contains(mark.kind) {
                let (a, b, detached) = mark.points(project)
                try check(
                    !detached && simd_distance(a, b) > 1e-7,
                    "Reattach or correct the collapsed drawing geometry before exporting.")
                let layer = SheetLayer.marks.dxf
                switch mark.kind {
                case .line: try polyline([a, b], closed: false, layer: layer)
                case .rectangle, .area:
                    try check(abs(a.x - b.x) > 1e-7 && abs(a.y - b.y) > 1e-7, "A drawing rectangle has collapsed.")
                    try polyline([a, Point2(b.x, a.y), b, Point2(a.x, b.y)], closed: true, layer: layer)
                case .circle:
                    try start("CIRCLE", "AcDbCircle", layer)
                    position(a)
                    text += " 40\n\(simd_distance(a,b))\n"
                default: break
                }
            }
        }
        if includeDraft && page.showsTally {
            for (i, item) in page.items.enumerated() {
                let layer = SheetLayer.tally.dxf + "-" + String(i + 1)
                switch item.path.kind {
                case .region: try polyline(item.path.points, closed: true, layer: layer + "-AREA")
                case .run: try polyline(item.path.points, closed: false, layer: layer + "-RUN")
                case .count:
                    for p in item.path.points {
                        try start("POINT", "AcDbPoint", layer + "-COUNT")
                        position(p)
                    }
                }
            }
        }
        try check(
            count > 0,
            includeDraft
                ? "No visible drawing geometry to export."
                : "There are no model outlines here. Enable 2D geometry for drafted lines or measurements.")
        try Task.checkCancellation()
        var header =
            "  0\nSECTION\n  2\nHEADER\n  9\n$ACADVER\n  1\nAC1015\n  9\n$INSUNITS\n 70\n4\n  9\n$HANDSEED\n  5\n\(handle(0x1001+count))\n  0\nENDSEC\n"
        header +=
            "  0\nSECTION\n  2\nTABLES\n  0\nTABLE\n  2\nLAYER\n  5\n2\n100\nAcDbSymbolTable\n 70\n\(layers.count)\n"
        for (i, layer) in layers.sorted().enumerated() {
            header +=
                "  0\nLAYER\n  5\n\(handle(0x100+i))\n330\n2\n100\nAcDbSymbolTableRecord\n100\nAcDbLayerTableRecord\n  2\n\(layer)\n 70\n0\n 62\n7\n  6\nContinuous\n"
        }
        header += "  0\nENDTAB\n  0\nENDSEC\n  0\nSECTION\n  2\nENTITIES\n"
        var output = Data(header.utf8)
        output.reserveCapacity(header.utf8.count + text.utf8.count + 22)
        output.append(contentsOf: text.utf8)
        output.append(contentsOf: "  0\nENDSEC\n  0\nEOF\n".utf8)
        return output
    }
}
