import CoreGraphics
import Foundation
import simd

extension SheetPen {
    func reference() {
        guard model.showsReference, let ref = project.tracing else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setAlpha(ref.opacity)
        if let image = ref.image(inverted: cyan) {
            let lo = layout.paper(ref.lower)
            let hi = layout.paper(ref.upper)
            ctx.setBlendMode(cyan ? .screen : .multiply)
            ctx.draw(image, in: CGRect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y))
        } else {
            ctx.setLineWidth(1.2)
            ctx.setStrokeColor(accent)
            for segment in ref.segments {
                ctx.move(to: layout.paper(segment.a))
                ctx.addLine(to: layout.paper(segment.b))
            }
            ctx.strokePath()
        }
    }
    private func paint(_ f: Feature, shade: Double, section: Bool) -> CGColor {
        if color {
            let rgb = f.finish.rgb
            let k = section ? 0.53 : 0.65 * shade
            let white = section ? 0.05 : 0.35
            return CGColor(
                srgbRed: Double(rgb.x) * k + white, green: Double(rgb.y) * k + white, blue: Double(rgb.z) * k + white,
                alpha: 1)
        }
        if section { return cut }
        return page.kind.elevation && shade < 0.90 ? light : paper
    }
    func renderGeometry() {
        let ratio = layout.ratio
        let paths = model.paths
        // Fill contiguous regions of one body in one path to avoid diagonal
        // tessellation seams. Strokes are separate physical boundaries.
        func position(_ v: PCPoint) -> CGPoint {
            layout.paper(Point2(v.x, page.kind == .ceiling ? -v.y : v.y))
        }
        var cursor = 0
        ctx.saveGState()
        ctx.setLineCap(.round)
        while cursor < paths.count {
            let path = paths[cursor]
            if path.kind == 1 || path.kind == 3 { break }
            let body = Int(path.body)
            let f = model.catalog[body]
            let area = CGMutablePath()
            let section = path.kind == 2
            repeat {
                let polygon = paths[cursor]
                let points = model.vertices(polygon)
                area.move(to: position(points.first!))
                for p in points.dropFirst() { area.addLine(to: position(p)) }
                area.closeSubpath()
                cursor += 1
            } while cursor < paths.count && paths[cursor].body == path.body && paths[cursor].kind == path.kind
                && abs(paths[cursor].light - path.light) < 0.025
            ctx.setFillColor(paint(f, shade: path.light, section: section))
            ctx.addPath(area)
            ctx.fillPath()
            if !section { materialTexture(f, region: area) }
            if page.showHatch {
                let b = area.boundingBoxOfPath.intersection(layout.drawing)
                if !b.isNull && b.width * b.height > 20 {
                    if section {
                        hatch(area, bounds: b, style: .cut, spacing: 4.75, tint: paper.copy(alpha: 0.76)!, weight: 0.46)
                    } else if color || [.interiors, .roof, .site].contains(page.kind) {
                        let pattern = f.finish.pattern ?? .smooth
                        let spacing = max(3, min(35, (f.finish.repeatMM ?? 440) * ratio))
                        let tint = quiet.copy(alpha: color ? 0.37 : 0.59)!
                        switch pattern {
                        case .glass:
                            hatch(
                                area, bounds: b, style: .cut, spacing: 8, tint: accent.copy(alpha: 0.44)!, weight: 0.53)
                        case .oakBoards, .darkBoards, .lap:
                            hatch(area, bounds: b, style: .plank, spacing: max(3.8, spacing * 0.24), tint: tint)
                        case .herringbone:
                            hatch(area, bounds: b, style: .parquet, spacing: max(5, spacing * 0.37), tint: tint)
                        case .standingSeam:
                            hatch(area, bounds: b, style: .standing, spacing: spacing, tint: tint)
                        case .pavers, .masonry, .subway, .shingle, .porcelain, .terrazzo:
                            hatch(
                                area, bounds: b, style: pattern == .porcelain ? .tile : .brick, spacing: spacing,
                                tint: tint)
                        case .grass, .mulch, .gravel:
                            hatch(area, bounds: b, style: .stipple, spacing: pattern == .grass ? 10 : 6, tint: tint)
                        default: break
                        }
                    }
                }
            }
        }
        for type: UInt32 in [1, 3] {
            let section = type == 3
            ctx.setStrokeColor(ink)
            for pass in 0...1 {
                if section && pass == 1 { break }
                let width: Double = section ? 1.22 : (pass == 1 ? 0.83 : 0.47)
                ctx.setLineWidth(width * factor)
                ctx.beginPath()
                var count = 0
                for p in paths.dropFirst(cursor) where p.kind == type {
                    let layer = model.layers[Int(p.body)]
                    if layer == .terrain && (page.kind == .site || page.kind == .grading) { continue }
                    let main = layer == .walls || layer == .roofs || layer == .structure
                    if !section && (pass == 1) != main { continue }
                    let a = model.points[Int(p.first)]
                    let b = model.points[Int(p.first) + 1]
                    if hypot(a.x - b.x, a.y - b.y) * ratio < 0.024 { continue }
                    ctx.move(to: position(a))
                    ctx.addLine(to: position(b))
                    count += 1
                    if count.isMultiple(of: 3000) { ctx.strokePath() }
                }
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }
    private enum Hatch { case cut, plank, parquet, standing, tile, brick, stipple }
    private func hatch(
        _ path: CGPath, bounds: CGRect, style: Hatch, spacing: Double, tint: CGColor, weight: Double = 0.38
    ) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.addPath(path)
        ctx.clip()
        ctx.setStrokeColor(tint)
        ctx.setLineWidth(weight * factor)
        let l = bounds.minX
        let r = bounds.maxX
        let b = bounds.minY
        let t = bounds.maxY
        let spacing = max(spacing, sqrt(bounds.width * bounds.height / 9600))
        func stroke(_ x: Double, _ y: Double, _ x2: Double, _ y2: Double) {
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addLine(to: CGPoint(x: x2, y: y2))
        }
        let x0 = floor(l / spacing) * spacing
        let y0 = floor(b / spacing) * spacing
        switch style {
        case .cut:
            let x = floor((l - bounds.height) / spacing) * spacing
            for p in stride(from: x, through: r, by: spacing) { stroke(p, b, p + bounds.height, t) }
        case .standing:
            for x in stride(from: x0, through: r, by: spacing) { stroke(x, b, x, t) }
        case .parquet:
            for y in stride(from: y0 - spacing, to: t + spacing, by: spacing) {
                for x in stride(from: x0 - 2 * spacing, to: r + spacing, by: 2 * spacing) {
                    stroke(x, y, x + spacing, y + spacing)
                    stroke(x + spacing, y + spacing, x + 2 * spacing, y)
                }
            }
        case .stipple:
            for (i, y) in stride(from: y0, through: t, by: spacing).enumerated() {
                for x in stride(from: x0 + Double(i % 2) * spacing * 0.5, through: r, by: spacing) {
                    stroke(x, y, x + 0.9, y + 0.33)
                }
            }
        case .plank, .brick, .tile:
            let height = style == .brick ? spacing * 0.52 : spacing
            let width = style == .plank ? spacing * 6 : spacing
            for (i, y) in stride(from: y0 - height, through: t, by: height).enumerated() {
                stroke(l, y, r, y)
                let offset =
                    style == .tile ? 0 : (style == .plank ? Double(i % 3) * width / 3 : Double(i % 2) * width / 2)
                for x in stride(from: x0 - width + offset, through: r, by: width) { stroke(x, y, x, y + height) }
            }
        }
        ctx.strokePath()
    }

    private func plant(_ f: Feature) {
        let center = layout.paper(f.xy)
        let r = f.size.x / 2 * layout.ratio
        guard r > 0.24 else { return }
        let tree = f.component?.category == .tree
        let n = tree ? 27 : 15
        let tint = color ? paint(f, shade: 0.84, section: false) : light
        let edge = color ? CGColor(srgbRed: 0.155, green: 0.31, blue: 0.20, alpha: 1) : quiet
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: CGFloat(f.id % 977) / 975)
        let path = CGMutablePath()
        for i in 0..<n {
            let a = 2 * Double.pi * Double(i) / Double(n)
            let b = 2 * Double.pi * (Double(i) + 0.5) / Double(n)
            let d = 2 * Double.pi * Double(i + 1) / Double(n)
            let radius = r * (0.79 + 0.055 * sin(Double(i) * 2.76))
            if i == 0 { path.move(to: CGPoint(x: r * 0.79, y: 0)) }
            path.addQuadCurve(
                to: CGPoint(x: radius * cos(d), y: radius * sin(d)),
                control: CGPoint(x: 1.14 * r * cos(b), y: 1.14 * r * sin(b)))
            if tree && i.isMultiple(of: 3) {
                let arm = 0.69 * r
                rule(0, 0, arm * cos(a), arm * sin(a), edge, 0.33)
            }
        }
        path.closeSubpath()
        ctx.setFillColor(tint.copy(alpha: 0.87)!)
        ctx.setStrokeColor(edge)
        ctx.setLineWidth(0.8 * factor)
        ctx.addPath(path)
        ctx.drawPath(using: .fillStroke)
        if tree {
            ctx.setLineWidth(0.34 * factor)
            ctx.setLineDash(phase: 0, lengths: [2, 2])
            ctx.strokeEllipse(in: CGRect(x: -r, y: -r, width: 2 * r, height: 2 * r))
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.setFillColor(edge)
            ctx.fillEllipse(in: CGRect(x: -1.6, y: -1.6, width: 3.2, height: 3.2))
            for i in 0..<9 {
                let a = Double(i) * 2.399
                let p = r * (0.45 + 0.21 * sin(a * 4.1))
                rule(0, 0, p * cos(a), p * sin(a), edge.copy(alpha: 0.56)!, 0.45)
            }
        } else {
            rule(-r * 0.28, 0, r * 0.28, 0, edge, 0.45)
            rule(0, -r * 0.28, 0, r * 0.28, edge, 0.45)
        }
        ctx.restoreGState()
    }
    func symbols() {
        for item in model.grades { drawSurvey(item.feature, item.study) }
        for f in model.plants { plant(f) }
        var used = [CGRect]()
        for e in model.openings {
            let wall = e.wall
            let o = e.aperture
            let u = wall.direction
            let v = Point2(-u.y, u.x)
            let start = wall.start + u * o.start
            let end = start + u * o.width
            let a = layout.paper(start)
            let b = layout.paper(end)
            if o.kind == .window {
                let offset = v * min(wall.size.y * 0.32, 42)
                for q in [offset, -offset] { line(layout.paper(start + q), layout.paper(end + q), accent, 0.74) }
                line(a, b, quiet, 0.4)
            } else if let part = project.features.first(where: {
                $0.mount?.apertureID == o.id && $0.mount?.wallID == wall.id
            }),
                let mount = part.mount
            {
                let sign: Double = mount.hingeAtStart ? 1 : -1
                let hinge = layout.paper(part.xy - part.direction * sign * part.size.x * 0.5)
                let startAngle = wall.radians + (sign < 0 ? .pi : 0)
                let delta = sign * mount.angle * .pi / 180
                ctx.setLineWidth(0.7 * factor)
                ctx.setStrokeColor(quiet)
                ctx.addArc(
                    center: hinge, radius: part.size.x * layout.ratio, startAngle: startAngle,
                    endAngle: startAngle + delta, clockwise: delta < 0)
                ctx.strokePath()
            } else if page.showSwings {
                // The aperture data has no hardware handing. A dashed arc is
                // explicitly marked as a graphical convention on the sheet.
                line(a, layout.paper(start + v * o.width), ink, 0.94)
                ctx.setLineWidth(0.58 * factor)
                ctx.setStrokeColor(quiet)
                ctx.setLineDash(phase: 0, lengths: [3, 2])
                ctx.addArc(
                    center: a, radius: o.width * layout.ratio, startAngle: wall.radians,
                    endAngle: wall.radians + Double.pi / 2, clockwise: false)
                ctx.strokePath()
                ctx.setLineDash(phase: 0, lengths: [])
            } else {
                line(a, b, quiet, 0.58, dash: [4, 3])
            }
            if page.showTags {
                let center = layout.paper((start + end) * 0.5)
                let w: Double = 25
                let h: Double = 13
                let r = CGRect(x: center.x - w * 0.5, y: center.y - h * 0.5, width: w, height: h)
                if used.contains(where: { $0.intersects(r) }) { continue }
                box(r, paper, stroke: accent, weight: 0.7)
                text(e.mark, center.x, center.y - 2.8, 8.4, accent, .mono, center: true)
                used.append(r)
            }
        }
        if page.showRooms {
            for room in model.rooms {
                let tag = model.level.flatMap { book.tag(for: room, level: $0.id) }
                let p = layout.paper(tag?.position ?? room.label)
                let name = tag?.name ?? room.name
                let width = min(165.0, max(79.0, Double(name.count) * 6.3 + 10))
                let r = CGRect(x: p.x - width / 2, y: p.y - 13, width: width, height: 26)
                guard room.area * layout.ratio * layout.ratio > 4200, !used.contains(where: { $0.intersects(r) }) else {
                    continue
                }
                let area =
                    (room.area / Basis.area.factor(model.units)).display(1) + " " + Basis.area.symbol(model.units)
                box(r, paper.copy(alpha: 0.89)!)
                text(name.uppercased(), p.x, p.y + 2, 9, ink, .bold, center: true, width: width - 4, spacing: 0.45)
                text(area, p.x, p.y - 9, 8.5, accent, .mono, center: true)
                used.append(r)
            }
        }
        if page.kind == .roof && page.showTags {
            for f in model.catalog
            where f.component?.category.roof == true && (!page.visibleOnly || f.visible)
                && !page.hidden.contains(.roofs)
            {
                let p = layout.paper(f.xy - Point2(-f.direction.y, f.direction.x) * f.size.y * 0.23)
                text((f.roofPitch * 12).display(2) + " / 12", p.x, p.y, 10, ink, .bold, center: true, knockout: true)
            }
        }
    }
}
