import AppKit
import simd

extension DrawingBoard {
    func drawPlacement(_ p: Point2, sheet: Bluebook, ctx: CGContext, scale k: CGFloat) {
        guard draft.tool.placement else { return }
        let layout = sheet.layout
        let color = CGColor(srgbRed: 0.08, green: 0.79, blue: 0.88, alpha: 1)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineWidth(1.6 / k)
        ctx.setStrokeColor(color)
        ctx.setFillColor(color.copy(alpha: 0.22)!)
        func footprint(_ points: [Point2]) {
            ctx.addLines(between: points.map(layout.paper))
            ctx.closePath()
            ctx.drawPath(using: .fillStroke)
        }
        func label(_ text: String, at point: Point2) {
            let a = layout.paper(point)
            SheetPen(ctx, plate: sheet).text(
                text, a.x, a.y + 16 / k, 11 / k, color, .bold, center: true, knockout: true)
        }
        let units = sheet.project.units
        switch draft.tool {
        case .wall:
            guard let first = draft.pending.first?.position, first != p else { return }
            let normal = simd_normalize(Point2(first.y - p.y, p.x - first.x)) * (draft.thickness / 2)
            footprint([first + normal, p + normal, p - normal, first - normal])
            label(units.length(simd_distance(first, p)), at: (first + p) / 2)
        case .room:
            guard let first = draft.pending.first?.position else { return }
            let lo = simd_min(first, p)
            let hi = simd_max(first, p)
            let pad = Point2(repeating: draft.thickness)
            for inset in [Point2.zero, pad] {
                let a = lo + inset
                let b = hi - inset
                if a.x >= b.x || a.y >= b.y { break }
                ctx.addLines(between: [a, Point2(b.x, a.y), b, Point2(a.x, b.y)].map(layout.paper))
                ctx.closePath()
            }
            ctx.drawPath(using: .eoFillStroke)
            label(units.length(hi.x - lo.x) + " × " + units.length(hi.y - lo.y), at: (lo + hi) / 2)
        case .opening:
            guard let wall = draft.project.closestWall(at: p, level: draft.activeLevel.id, tolerance: draft.wallSnap)
            else { return }
            let mid = dot(p - wall.start, wall.direction)
            footprint(wall.footprint(from: mid - draft.thickness * 0.5, to: mid + draft.thickness * 0.5))
            label(units.length(mid) + " from start", at: p)
        case .fixture(let type):
            var kit = FixtureKit(level: draft.activeLevel, kind: type)
            kit.origin = p
            kit.size = draft.furnitureSize
            kit.yaw = draft.rotation
            if let parts = try? kit.parts() {
                for f in parts { footprint(f.footprint()) }
            }
        case .move(let id):
            if let edit = try? draft.placement(at: p, previewing: true), let f = edit.project[id] {
                let group = edit.project.fixtureGroup(f)
                for part in edit.project.features where part.id == id || (group != nil && part.group == group) {
                    footprint(part.planOutline(draft.studio.scene))
                }
            }
        default: break
        }
    }
}
