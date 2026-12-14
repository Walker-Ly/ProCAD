import CoreGraphics
import CoreText
import Foundation
import simd

extension SheetPen {
    func dimensions() {
        guard page.showDimensions, model.count > 0 else { return }
        // In a combined floor/site drawing, measure the building itself.
        // Keep the dimension lines outside the whole visible site.
        let low = model.wallBounds?.lo ?? model.lo
        let high = model.wallBounds?.hi ?? model.hi
        let lo = layout.paper(low)
        let hi = layout.paper(high)
        let span = high - low
        let margin = simd_max(model.hi - high, Point2.zero) * layout.ratio
        if hi.x - lo.x > 8 {
            dimension(CGPoint(x: lo.x, y: hi.y), hi, distance: span.x, offset: 29 + margin.y, tint: accent)
        }
        if hi.y - lo.y > 8 {
            dimension(CGPoint(x: hi.x, y: lo.y), hi, distance: span.y, offset: -28 - margin.x, tint: accent)
        }
        if page.kind == .floor || page.kind == .interiors {
            for axis in 0...1 {
                let other = 1 - axis
                let walls = model.catalog.filter {
                    $0.component?.category == .wall && $0.levelID == model.level?.id
                        && (!page.visibleOnly || $0.visible) && abs($0.direction[axis]) > 0.999999
                }
                guard let front = walls.map({ $0.xy[other] }).min(), !page.hidden.contains(.walls) else { continue }
                var stations = walls.filter { abs($0.xy[other] - front) < 1e-5 }.flatMap {
                    [$0.start[axis], $0.end[axis]]
                }
                for e in model.openings {
                    guard abs(e.wall.direction[axis]) > 0.999999,
                        abs(e.wall.xy[other] - front) < 1e-5
                    else { continue }
                    let x = e.wall.start[axis] + e.wall.direction[axis] * e.aperture.start
                    stations.append(x)
                    stations.append(x + e.wall.direction[axis] * e.aperture.width)
                }
                stations.sort()
                if stations.count <= 2 { continue }
                for (x, y) in zip(stations, stations.dropFirst()) {
                    let width = Double(model.units.length(y - x).count) * 4.78 + 6
                    guard (y - x) * layout.ratio > width else { continue }
                    var start = low
                    var end = low
                    start[axis] = x
                    end[axis] = y
                    dimension(
                        layout.paper(start), layout.paper(end), distance: y - x,
                        offset: (axis == 0 ? -1.0 : 1.0) * (26 + max(0, low[other] - model.lo[other]) * layout.ratio),
                        tint: quiet, small: true)
                }
            }
        } else if !page.kind.plan, let levels = project.building?.levels {
            var last = -Double.infinity
            for level in levels.sorted(by: { $0.elevation < $1.elevation }) {
                let y = layout.paper(Point2(0, level.elevation)).y
                if y < layout.drawing.minY + 4 || y > layout.drawing.maxY - 20 || y - last < 20 { continue }
                last = y
                rule(lo.x - 38, y, hi.x + 8, y, quiet, 0.42, dash: [11, 3, 2, 3])
                text(
                    model.units.length(level.elevation), lo.x - 4, y + 4, 8, accent, .mono, right: true, width: 72,
                    knockout: true)
            }
        }
    }
    private func dimension(
        _ a: CGPoint, _ b: CGPoint, distance: Double, offset: Double, tint: CGColor, small: Bool = false
    ) {
        let v = Point2(b.x - a.x, b.y - a.y)
        let span = simd_length(v)
        guard span > 0.001 else { return }
        let u = v / span
        let n = Point2(-u.y, u.x)
        let dir: Double = offset < 0 ? -1 : 1
        func p(_ pt: CGPoint, _ d: Double, _ s: Double = 0) -> CGPoint {
            CGPoint(x: pt.x + d * n.x + s * u.x, y: pt.y + d * n.y + s * u.y)
        }
        let height = small ? 7.7 : 9.4
        for pt in [a, b] {
            line(p(pt, dir * 3), p(pt, offset + dir * 4.5), quiet, 0.42)
            line(p(pt, offset - 2.7, -2.7), p(pt, offset + 2.7, 2.7), tint, 1.04)
        }
        line(p(a, offset, -3.4), p(b, offset, 3.4), tint, 0.62)
        let middle = p(a, offset, span * 0.5)
        var angle = atan2(u.y, u.x)
        if angle > Double.pi * 0.5 { angle -= Double.pi }
        if angle < -Double.pi * 0.5 { angle += Double.pi }
        let shift = offset * dir < 5 ? 4.0 : (dir < 0 ? -height - 3 : 4)
        text(
            model.units.length(distance), middle.x - shift * sin(angle), middle.y + shift * cos(angle), height, tint,
            .mono, center: true,
            angle: angle, width: small ? span - 4 : max(150, span - 3), knockout: true)
    }
    private func note(_ value: String, anchor: CGPoint, leader: Bool, direction: Bool, tint: CGColor) {
        let size: Double = leader ? 10 : 11
        let width: Double = leader ? 180 : 250
        let label = value.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
        let source = NSAttributedString(
            string: label, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let typesetter = CTTypesetterCreateWithAttributedString(source)
        var lines = [String]()
        var start = 0
        var longest = 0.0
        while start < source.length {
            let length = CTTypesetterSuggestLineBreak(typesetter, start, width)
            if length <= 0 { break }
            let range = NSRange(location: start, length: length)
            let line = source.attributedSubstring(from: range)
            longest = max(longest, CTLineGetTypographicBounds(CTLineCreateWithAttributedString(line), nil, nil, nil))
            lines.append(line.string)
            start += length
        }
        let safe = layout.drawing.insetBy(dx: 5, dy: 5)
        let h = Double(lines.count) * (size + 3)
        var facing = direction
        if anchor.x + longest > safe.maxX { facing = false }
        if anchor.x - longest < safe.minX { facing = true }
        let center = min(safe.maxX - longest / 2, max(safe.minX + longest / 2, anchor.x))
        let x = leader ? anchor.x : center
        var top = anchor.y + h * 0.5 - size
        if leader {
            top = anchor.y + h > safe.maxY ? anchor.y - size - 5 : anchor.y + h - size
            let reach = max(30, longest)
            rule(anchor.x, anchor.y, anchor.x + (facing ? reach : -reach), anchor.y, tint, 0.8)
        }
        top = max(safe.minY + h - size, min(safe.maxY - size, top))
        for (j, row) in lines.enumerated() {
            text(
                row, x, top - Double(j) * (size + 3), size, tint, .bold, center: !leader, right: leader && !facing,
                width: width + 3, knockout: true)
        }
    }
    func markup(_ mark: DraftMark, selected: Bool) {
        let (p, q, dangling) = mark.points(project)
        let a = layout.paper(p)
        let b = layout.paper(q)
        let tint = dangling ? CGColor(srgbRed: 0.96, green: 0.29, blue: 0.21, alpha: 1) : (selected ? accent : ink)
        let dash: [CGFloat] = mark.dashed ? [5, 3] : []
        let r = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        ctx.saveGState()
        ctx.setLineWidth((selected ? 1.8 : 0.92) * factor)
        ctx.setStrokeColor(tint)
        ctx.setLineDash(phase: 0, lengths: dash)
        let d = mark.dimension(project)
        switch mark.kind {
        case .line: line(a, b, tint, 0.95, dash: dash)
        case .rectangle: ctx.stroke(r)
        case .area:
            ctx.setFillColor(accent.copy(alpha: 0.15)!)
            ctx.fill(r)
            ctx.stroke(r)
            let title = (d / Basis.area.factor(model.units)).display(2) + " " + Basis.area.symbol(model.units)
            text(title, r.midX, r.midY - 3, 10, tint, .bold, center: true, knockout: true)
        case .circle:
            let radius = d * layout.ratio
            ctx.strokeEllipse(in: CGRect(x: a.x - radius, y: a.y - radius, width: 2 * radius, height: 2 * radius))
        case .leader:
            line(a, b, tint, 0.86, dash: dash)
            let v = Point2(a.x - b.x, a.y - b.y)
            if simd_length(v) > 0.01 {
                let u = simd_normalize(v)
                let w = Point2(-u.y, u.x)
                for side: Double in [-1, 1] {
                    let tip = Point2(a.x, a.y) - u * 7 + w * (side * 2)
                    line(a, CGPoint(x: tip.x, y: tip.y), tint, 1)
                }
            }
            note(mark.text, anchor: b, leader: true, direction: b.x > a.x, tint: tint)
        case .note:
            note(mark.text, anchor: a, leader: false, direction: false, tint: tint)
        case .dimension:
            dimension(a, b, distance: d, offset: mark.offset, tint: tint)
        case .horizontal:
            let y = mark.offset >= 0 ? r.maxY : r.minY
            rule(a.x, a.y, a.x, y, tint, 0.47)
            rule(b.x, b.y, b.x, y, tint, 0.47)
            dimension(CGPoint(x: r.minX, y: y), CGPoint(x: r.maxX, y: y), distance: d, offset: mark.offset, tint: tint)
        case .vertical:
            let x = mark.offset >= 0 ? r.minX : r.maxX
            rule(a.x, a.y, x, a.y, tint, 0.47)
            rule(b.x, b.y, x, b.y, tint, 0.47)
            dimension(CGPoint(x: x, y: r.minY), CGPoint(x: x, y: r.maxY), distance: d, offset: mark.offset, tint: tint)
        case .cloud:
            let corners = [
                CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY),
                CGPoint(x: r.minX, y: r.maxY),
            ]
            ctx.move(to: corners[0])
            for i in corners.indices {
                let from = corners[i]
                let to = corners[(i + 1) % 4]
                let v = Point2(to.x - from.x, to.y - from.y)
                let count = Int(min(450, max(1, (simd_length(v) / 12).rounded())))
                let step = v / Double(count)
                for j in 1...count {
                    let target = Point2(from.x, from.y) + step * Double(j)
                    let handle = target - step * 0.5 + Point2(step.y, -step.x) * 0.8
                    ctx.addQuadCurve(to: CGPoint(x: target.x, y: target.y), control: CGPoint(x: handle.x, y: handle.y))
                }
            }
            ctx.closePath()
            ctx.strokePath()
        }
        if selected || dangling {
            for point in [a, b] {
                box(CGRect(x: point.x - 2.5, y: point.y - 2.5, width: 5, height: 5), paper, stroke: tint)
            }
        }
        ctx.restoreGState()
    }
}
