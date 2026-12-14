import CoreGraphics
import Foundation
import simd

extension SheetPen {
    func drawSurvey(_ f: Feature, _ study: GradeStudy) {
        guard let grid = f.grade else { return }
        let paperPoints = grid.elevations.indices.map { layout.paper(grid.point($0, in: f)) }
        let perimeter = f.footprint().map(layout.paper)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if page.kind == .site || model.grades.count > 1 {
            var visible = false
            for path in model.paths where path.kind == 0 && model.catalog[Int(path.body)].id == f.id {
                let vertices = model.vertices(path).map { layout.paper($0.value) }
                ctx.addLines(between: vertices)
                ctx.closePath()
                visible = true
            }
            if !visible { return }
            ctx.clip()
        }
        if color && page.kind == .grading {
            func triangle(_ a: Int, _ b: Int, _ c: Int) {
                let z = (grid.height(a) + grid.height(b) + grid.height(c)) / 3 + f.origin.z
                let k = (z - study.low) / max(0.000001, study.high - study.low)
                ctx.setFillColor(
                    red: 0.68 + 0.28 * k, green: 0.82 + 0.068 * sin(k * Double.pi), blue: 0.88 - 0.29 * k, alpha: 1)
                ctx.addLines(between: [paperPoints[a], paperPoints[b], paperPoints[c]])
                ctx.closePath()
                ctx.fillPath()
            }
            for j in 0..<(grid.rows - 1) {
                for i in 0..<(grid.columns - 1) {
                    let a = j * grid.columns + i
                    triangle(a, a + 1, a + grid.columns + 1)
                    triangle(a, a + grid.columns + 1, a + grid.columns)
                }
            }
        }
        ctx.setLineWidth(1.35 * factor)
        ctx.setStrokeColor(ink)
        ctx.addLines(between: perimeter)
        ctx.closePath()
        ctx.strokePath()
        if page.kind == .grading {
            for j in 1..<(grid.rows - 1) {
                let a = j * grid.columns
                line(paperPoints[a], paperPoints[a + grid.columns - 1], soft, 0.37, dash: [2, 3])
            }
            for i in 1..<(grid.columns - 1) {
                line(paperPoints[i], paperPoints[(grid.rows - 1) * grid.columns + i], soft, 0.37, dash: [2, 3])
            }
        }
        var candidates = [Double: GradeStudy.Line]()
        for major in [false, true] {
            ctx.setLineWidth(factor * (major ? 1.15 : 0.58))
            ctx.setStrokeColor(major ? accent : quiet)
            var count = 0
            for l in study.contours {
                let index = (l.height / grid.interval).rounded()
                if (index.truncatingRemainder(dividingBy: 5) == 0) != major { continue }
                ctx.move(to: layout.paper(l.a))
                ctx.addLine(to: layout.paper(l.b))
                if let old = candidates[l.height] {
                    if simd_distance_squared(old.a, old.b) < simd_distance_squared(l.a, l.b) {
                        candidates[l.height] = l
                    }
                } else {
                    candidates[l.height] = l
                }
                count += 1
                if count.isMultiple(of: 3000) { ctx.strokePath() }
            }
            ctx.strokePath()
        }
        guard page.kind == .grading else { return }
        let xStep = f.size.x * layout.ratio / Double(grid.columns - 1)
        let yStep = f.size.y * layout.ratio / Double(grid.rows - 1)
        let moduloX = Int(min(100, max(1, ceil(56 / max(xStep, 0.01)))))
        let moduloY = Int(min(100, max(1, ceil(22 / max(yStep, 0.01)))))
        var labels = [CGRect]()
        if page.showTags {
            for (i, p) in paperPoints.enumerated() {
                rule(p.x - 3, p.y, p.x + 3, p.y, ink, 0.84)
                rule(p.x, p.y - 3, p.x, p.y + 3, ink, 0.84)
                let row = i / grid.columns
                let col = i % grid.columns
                guard row.isMultiple(of: moduloY), col.isMultiple(of: moduloX) else { continue }
                let x = p.x + (col == grid.columns - 1 ? -5 : 5)
                let y = p.y + (row == grid.rows - 1 ? -11 : 5)
                let value = grid.height(i) + f.origin.z
                text(unitsText(value), x, y, 8.2, ink, .mono, right: col == grid.columns - 1, width: 68, knockout: true)
                labels.append(CGRect(x: x - (col == grid.columns - 1 ? 57 : 3), y: y - 4, width: 62, height: 14))
            }
        }
        if candidates.count > 1000 { return }
        for z in candidates.keys.sorted() {
            guard let line = candidates[z], simd_distance(line.a, line.b) * layout.ratio > 66 else { continue }
            let p = layout.paper((line.a + line.b) / 2)
            let r = CGRect(x: p.x - 28, y: p.y - 17, width: 56, height: 34)
            if labels.contains(where: { $0.intersects(r) }) { continue }
            let delta = line.b - line.a
            var angle = atan2(delta.y, delta.x)
            if angle > Double.pi / 2 { angle -= Double.pi }
            if angle < -Double.pi / 2 { angle += Double.pi }
            text(
                unitsText(z), p.x + sin(angle) * 2.5, p.y - cos(angle) * 2.5, 8, accent, .mono, center: true,
                angle: angle, knockout: true)
            labels.append(r)
        }
    }
    private func unitsText(_ z: Double) -> String {
        model.units == .metric ? (z / 1000).display(3) + " m" : model.units.length(z)
    }
    func gradingKey(_ x: Double, _ y: Double, _ width: Double) {
        guard let item = model.grades.first else { return }
        if model.grades.count > 1 {
            text("\(model.grades.count) terrain grids", x, y - 21, 10, ink, .bold)
            text("See individual grade reports", x, y - 38, 9, quiet, width: width)
            return
        }
        let m = item.study
        let volume = Basis.volume.factor(model.units)
        let symbol = " " + Basis.volume.symbol(model.units)
        let values = [
            ("Surface", item.feature.grade?.proposed == true ? "Proposed" : "Existing"),
            ("Interval", unitsText(item.feature.grade?.interval ?? 0)),
            ("Cut", (m.cut / volume).display(2) + symbol), ("Fill", (m.fill / volume).display(2) + symbol),
            ("Max grade", (m.maximumGrade * 100).display(2) + "%"),
        ]
        for (i, row) in values.enumerated() {
            let pos = y - 21 - Double(i) * 19
            text(row.0, x, pos, 9.5, quiet)
            text(row.1, x + width, pos, 9.5, ink, .mono, right: true, width: width - 62)
        }
    }
}
