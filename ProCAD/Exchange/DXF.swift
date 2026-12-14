import Foundation
import simd

/// ASCII model-space centerlines only. Unsupported entities are counted and
/// excluded. Straight paths in inserted blocks retain their affine placement.
enum DXF {
    private struct Pair {
        var code: Int
        var text: String
        func number() throws -> Double {
            guard let n = Double(text), n.isFinite, abs(n) <= 1e12 else {
                throw CADFailure("Invalid numeric value in DXF entity.")
            }
            return n
        }
    }
    private struct Stroke: Hashable {
        let a, b: Point2
        let layer: String
    }
    private struct Block {
        let base: Point2
        let supported: Bool
        var members = [Entity]()
    }
    private struct Entity {
        let type: String
        let attrs: ArraySlice<Pair>
        func text(_ code: Int, _ fallback: String = "") -> String {
            attrs.first(where: { $0.code == code })?.text ?? fallback
        }
        func number(_ code: Int, _ fallback: Double? = nil) throws -> Double {
            if let p = attrs.first(where: { $0.code == code }) { return try p.number() }
            if let fallback { return fallback }
            throw CADFailure("DXF \(type) is missing group \(code).")
        }
        func planar() throws -> Bool {
            try attrs.allSatisfy { p in
                switch p.code {
                case 30, 31, 38, 39, 67, 210, 220: return try p.number() == 0
                case 42: return type == "INSERT" ? true : try p.number() == 0
                case 230: return try p.number() == 1
                default: return true
                }
            }
        }
    }
    private struct Frame {
        var offset = Point2.zero
        var x = Point2(1, 0)
        var y = Point2(0, 1)
        func vector(_ p: Point2) -> Point2 { x * p.x + y * p.y }
        func apply(_ p: Point2) -> Point2 { offset + vector(p) }
        func placing(_ entity: Entity, base: Point2) throws -> Frame {
            let insert = try Point2(entity.number(10), entity.number(20))
            let sx = try entity.number(41, 1)
            let sy = try entity.number(42, 1)
            try check(sx != 0 && sy != 0, "Singular DXF insert.")
            let degrees = try entity.number(50, 0).truncatingRemainder(dividingBy: 360)
            let direction: Point2
            if degrees.truncatingRemainder(dividingBy: 90) == 0 {
                direction = [Point2(1,0), Point2(0,1), Point2(-1,0), Point2(0,-1)][(Int(degrees / 90) + 4) % 4]
            } else {
                let angle = degrees * .pi / 180
                direction = Point2(cos(angle), sin(angle))
            }
            let dx = vector(direction * sx)
            let dy = vector(Point2(-direction.y, direction.x) * sy)
            return Frame(offset: apply(insert) - dx * base.x - dy * base.y, x: dx, y: dy)
        }
    }

    static func decode(_ data: Data, name: String) throws -> PlanDrawing {
        try check(data.count <= 16 * 1024 * 1024, "DXF exceeds the 16 MB import limit.")
        guard let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
            !raw.contains("\0")
        else { throw CADFailure("ASCII DXF is required. Binary DXF is unsupported.") }
        let source = raw.hasPrefix("\u{FEFF}") ? String(raw.dropFirst()) : raw
        var rows = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        while rows.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { rows.removeLast() }
        try check(
            rows.count > 2 && rows.count.isMultiple(of: 2) && rows.count < 1_500_000,
            "Incomplete or oversized DXF group list.")
        var pairs: [Pair] = []
        for i in stride(from: 0, to: rows.count, by: 2) {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard let code = Int(rows[i].trimmingCharacters(in: .whitespaces)) else {
                throw CADFailure("Invalid DXF group at line \(i+1).")
            }
            pairs.append(Pair(code: code, text: rows[i + 1].trimmingCharacters(in: .whitespaces)))
        }
        var scale: Double?
        var section = ""
        var skipped = 0
        var index = 0
        var segments: [PlanSegment] = []
        var eof = false
        // Read definitions separately. Only model-space occurrences generate walls.
        var block: String?
        var definitions = [String: Block]()
        var model = [Entity]()
        while index < pairs.count {
            let pair = pairs[index]
            index += 1
            if pair.code == 9 && section == "HEADER" && pair.text.uppercased() == "$INSUNITS" && index < pairs.count {
                if pairs[index].code == 70, let unit = Int(pairs[index].text) {
                    scale = [1: 25.4, 2: 304.8, 4: 1, 5: 10, 6: 1000, 7: 1_000_000, 10: 914.4, 14: 100][unit]
                }
            }
            guard pair.code == 0 else { continue }
            let type = pair.text.uppercased()
            if type == "SECTION" {
                try check(index < pairs.count && pairs[index].code == 2 && section.isEmpty, "Invalid DXF section.")
                section = pairs[index].text.uppercased()
                index += 1
                continue
            }
            if type == "ENDSEC" {
                try check(block == nil, "Unterminated DXF block.")
                section = ""
                continue
            }
            if type == "EOF" {
                eof = true
                break
            }
            guard section == "ENTITIES" || section == "BLOCKS" else { continue }
            let first = index
            while index < pairs.count && pairs[index].code != 0 { index += 1 }
            let entity = Entity(type: type, attrs: pairs[first..<index])
            if section == "ENTITIES" {
                model.append(entity)
            } else if type == "BLOCK" {
                let key = entity.text(2).uppercased()
                try check(block == nil && !key.isEmpty && definitions[key] == nil, "Invalid or duplicate DXF block.")
                block = key
                definitions[key] = try Block(
                    base: Point2(entity.number(10, 0), entity.number(20, 0)),
                    supported: entity.planar() && Int(entity.number(70, 0)) & 12 == 0)
            } else if type == "ENDBLK" {
                block = nil
            } else if let block {
                definitions[block]!.members.append(entity)
            }
        }
        try check(eof && section.isEmpty, "DXF is truncated or missing ENDSEC or EOF.")
        var remaining = 1_000_000
        var active = Set<String>()
        var seen = Set<Stroke>()
        var duplicates = 0
        func visit(_ entities: [Entity], frame: Frame, inherited: String) throws {
            var cursor = 0
            while cursor < entities.count {
                try Task.checkCancellation()
                let e = entities[cursor]
                cursor += 1
                remaining -= 1 + e.attrs.count
                try check(remaining >= 0, "DXF expansion limit reached.")
                let own = e.text(8, "0")
                let layer = own == "0" ? inherited : own
                try check(layer.count <= 256, "DXF layer name exceeds import limit.")
                var vertices = [Entity]()
                if e.type == "POLYLINE" {
                    while cursor < entities.count && entities[cursor].type == "VERTEX" {
                        let v = entities[cursor]
                        remaining -= 1 + v.attrs.count
                        try check(remaining >= 0, "DXF expansion limit reached.")
                        vertices.append(v)
                        cursor += 1
                    }
                    try check(cursor < entities.count && entities[cursor].type == "SEQEND", "Unterminated DXF polyline.")
                    cursor += 1
                }
                guard ["LINE", "LWPOLYLINE", "POLYLINE", "INSERT"].contains(e.type), try e.planar() else {
                    skipped += 1
                    continue
                }
                if e.type == "INSERT" {
                    let key = e.text(2).uppercased()
                    guard let definition = definitions[key], definition.supported,
                        try e.number(70, 1) == 1, try e.number(71, 1) == 1
                    else { skipped += 1; continue }
                    try check(active.count < 24 && active.insert(key).inserted, "Recursive or excessively nested DXF insert.")
                    let next = try frame.placing(e, base: definition.base)
                    try visit(definition.members, frame: next, inherited: layer)
                    active.remove(key)
                    continue
                }
                var path = [Point2]()
                if e.type == "LINE" {
                    path = try [Point2(e.number(10), e.number(20)), Point2(e.number(11), e.number(21))]
                } else {
                    let flags = try e.number(70, 0)
                    guard [0.0, 1, 128, 129].contains(flags) else { skipped += 1; continue }
                    if e.type == "POLYLINE" {
                        guard try vertices.allSatisfy({ try $0.planar() && $0.number(70, 0) == 0 }) else {
                            skipped += 1
                            continue
                        }
                        path = try vertices.map { try Point2($0.number(10), $0.number(20)) }
                    } else {
                        var x: Double?
                        for attr in e.attrs {
                            if attr.code == 10 {
                                try check(x == nil, "Malformed DXF vertex.")
                                x = try attr.number()
                            } else if attr.code == 20 {
                                guard let value = x else { throw CADFailure("DXF vertex is missing X.") }
                                path.append(Point2(value, try attr.number()))
                                x = nil
                            }
                        }
                        let declared = try e.number(90)
                        try check(x == nil && Double(path.count) == declared, "Inconsistent polyline vertex count.")
                    }
                    try check(path.count >= 2, "DXF polyline requires two vertices.")
                    if Int(flags) & 1 != 0 && path.first != path.last { path.append(path[0]) }
                }
                let points = path.map(frame.apply)
                try check(points.allSatisfy { abs($0.x) <= 1e12 && abs($0.y) <= 1e12 }, "DXF placement outside range.")
                for (a, b) in zip(points, points.dropFirst()) {
                    if a == b { skipped += 1; continue }
                    let forward = (a.x, a.y) < (b.x, b.y)
                    let stroke = Stroke(a: forward ? a : b, b: forward ? b : a, layer: layer)
                    guard seen.insert(stroke).inserted else { duplicates += 1; continue }
                    try check(segments.count < 16384, "Too many plan segments. Isolate the wall layers before importing.")
                    segments.append(PlanSegment(a: a, b: b, layer: layer))
                }
            }
        }
        try visit(model, frame: Frame(), inherited: "0")
        guard let initial = segments.first else {
            throw CADFailure("No supported straight model-space paths. Check the DXF layers and block definitions.")
        }
        var lo = initial.a
        var hi = lo
        for s in segments {
            lo = simd_min(lo, simd_min(s.a, s.b))
            hi = simd_max(hi, simd_max(s.a, s.b))
        }
        var notes = ["Drawing paths become wall centerlines. Line weights and widths are ignored."]
        if duplicates > 0 { notes.append("Removed \(duplicates) duplicate same-layer wall paths.") }
        if skipped > 0 {
            notes.append(
                "Skipped \(skipped) unsupported entities or empty segments, including any arcs, blocks or off-plane geometry."
            )
        }
        if scale == nil { notes.append("No supported drawing unit. Calibrate or enter millimeters per unit.") }
        return PlanDrawing(name: name, segments: segments, minimum: lo, maximum: hi, mmPerUnit: scale, notices: notes)
    }
}
