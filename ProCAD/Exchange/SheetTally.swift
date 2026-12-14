import CoreGraphics
import Foundation

extension SheetPen {
    private func tint(_ i: Int) -> CGColor {
        let colors: [UInt32] =
            cyan
            ? [0x6FF4DE, 0xF9CB77, 0xB7CBFF, 0xFCAAAB, 0xB7F2A1, 0xE5B1FF]
            : [0x007D73, 0xAD5711, 0x245BA3, 0xAE394D, 0x437626, 0x92498D]
        let c = colors[i % colors.count]
        return CGColor(
            srgbRed: Double(c >> 16) / 255, green: Double(c >> 8 & 255) / 255,
            blue: Double(c & 255) / 255, alpha: 1)
    }

    func tally(_ item: TallyItem, index: Int, selected: Bool) {
        let path = item.path
        let points = path.points.map(layout.paper)
        let color = tint(index)
        let weight = (selected ? 2.6 : 1.55) * factor
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.setStrokeColor(color)
        ctx.setLineWidth(weight)
        let tag = String(index + 1)
        if path.kind == .count {
            for p in points {
                station(at: p, symbol: item.symbol, tint: color)
                text(tag, p.x + 9, p.y + 4, 8, color, .bold, knockout: true)
            }
        } else {
            ctx.addLines(between: points)
            if path.kind == .region {
                ctx.closePath()
                ctx.setFillColor(color.copy(alpha: 0.16)!)
                ctx.drawPath(using: .fillStroke)
            } else {
                ctx.strokePath()
            }
            let point = layout.paper(path.label)
            let label = tag + "   /   " + item.formatted(model.units)
            let center = min(layout.drawing.maxX - 75, max(layout.drawing.minX + 75, point.x))
            text(
                label, center, point.y + (path.kind == .region ? -3 : 5), 10, color, .bold, center: true,
                width: 144, knockout: true)
        }
        if selected || path.kind == .run {
            let size = selected ? 5.6 : 3.6
            for p in points {
                box(
                    CGRect(x: p.x - size / 2, y: p.y - size / 2, width: size, height: size), paper, stroke: color,
                    weight: 1)
            }
        }
        ctx.restoreGState()
    }

    func station(at p: CGPoint, symbol: TallySymbol, tint: CGColor) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: p.x, y: p.y)
        ctx.setStrokeColor(tint)
        ctx.setFillColor(paper)
        ctx.setLineWidth(1.25 * factor)
        let box = CGRect(x: -6.5, y: -6.5, width: 13, height: 13)
        if symbol == .post || symbol == .drain { ctx.addRect(box) } else { ctx.addEllipse(in: box) }
        ctx.drawPath(using: .fillStroke)
        switch symbol {
        case .post, .light:
            let a: Double = symbol == .post ? 6.5 : 4.6
            rule(-a, -a, a, a, tint, 1)
            rule(-a, a, a, -a, tint, 1)
        case .drain:
            for j in -1...1 { rule(-4, Double(j) * 3, 4, Double(j) * 3, tint, 1) }
        case .marker:
            ctx.setFillColor(tint)
            ctx.fillEllipse(in: CGRect(x: -2.6, y: -2.6, width: 5.2, height: 5.2))
        case .water, .switchPoint:
            text(symbol == .water ? "W" : "S", 0, -3, 8.5, tint, .bold, center: true)
        case .outlet:
            for i: Double in [-2, 2] { rule(i, -7.5, i, 7.5, tint, 1.15) }
        case .planting:
            for _ in 0..<3 {
                ctx.rotate(by: Double.pi / 3)
                rule(-5, 0, 5, 0, tint, 1)
            }
        }
    }

    func tallyKey(_ x: Double, _ y: Double, _ width: Double) {
        let capacity = max(1, Int((y - layout.panel.minY - 310) / 18))
        for (i, item) in page.items.prefix(capacity).enumerated() {
            let cy = y - 21 - Double(i) * 18
            text(String(i + 1), x, cy, 9.2, tint(i), .bold, width: 20)
            text(item.name, x + 22, cy, 9.1, ink, width: width - 90)
            text(item.formatted(model.units), x + width, cy, 9, tint(i), .bold, right: true, width: 66)
        }
        if page.items.count > capacity {
            text(
                "+\(page.items.count-capacity) more in takeoff CSV", x, y - 21 - Double(capacity) * 18, 8.6, quiet,
                width: width)
        }
    }
}
