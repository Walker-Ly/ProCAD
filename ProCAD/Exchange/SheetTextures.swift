import CoreGraphics
import Foundation

extension SheetPen {
    func materialTexture(_ feature: Feature, region: CGPath) {
        guard color, let tile = model.materials.image(for: feature.finish) else { return }
        let b = region.boundingBoxOfPath
        guard b.width * b.height > 40 else { return }
        let sample = feature.finish.sampleID != nil
        let repeatMM = feature.finish.pattern == .lap ? 1850 : feature.finish.repeatMM ?? 1000
        let width = repeatMM * layout.ratio
        let height = width * CGFloat(tile.height) / CGFloat(tile.width)
        // Tiny repetitions cannot be resolved on the printed sheet. The
        // vector fill still carries the stored diffuse color.
        guard min(width, height) >= 4, max(width, height) < 20000 else { return }
        ctx.saveGState()
        ctx.addPath(region)
        ctx.clip()
        let center = page.kind.plan ? layout.paper(feature.xy) : CGPoint(x: b.midX, y: b.midY)
        ctx.translateBy(x: center.x, y: center.y)
        let r = page.kind.plan ? feature.radians : 0
        ctx.rotate(by: r + (feature.finish.grainAngle ?? 0) * Double.pi / 180)
        ctx.setAlpha(sample ? 0.90 : (feature.finish.pattern == .lap ? 0.14 : 0.52))
        ctx.interpolationQuality = .high
        ctx.draw(tile, in: CGRect(x: -width / 2, y: -height / 2, width: width, height: height), byTiling: true)
        ctx.restoreGState()
    }
    func finishKey(_ x: Double, _ y: Double, _ width: Double) {
        let entries = Set(model.paths.filter { $0.kind == 0 || $0.kind == 2 }.map { Int($0.body) })
        var seen = Set<FinishKey>()
        var row = 0
        let kinds: [Category] =
            page.kind == .roof
            ? [.gableRoof, .shedRoof, .soffit, .cladding]
            : [.flooring, .counter, .cabinet, .furniture, .deck, .baseboard, .wall]
        for category in kinds {
            for i in entries.sorted() where model.catalog[i].component?.category == category {
                let f = model.catalog[i].finish
                guard seen.insert(FinishKey(category, f)).inserted else { continue }
                if row == 5 { return }
                let y = y - 22 - Double(row) * 19
                let rgb = f.rgb
                let tint = CGColor(srgbRed: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
                let r = CGRect(x: x, y: y - 2, width: 13, height: 11)
                box(r, tint, stroke: quiet, weight: 0.45)
                if let sample = model.materials.image(for: f) {
                    ctx.saveGState()
                    ctx.setAlpha(0.55)
                    ctx.draw(sample, in: r)
                    ctx.restoreGState()
                }
                text(category.rawValue, x + 19, y, 8.7, quiet, width: 58)
                text(f.name, x + width, y, 9.3, ink, .bold, right: true, width: width - 76)
                row += 1
            }
        }
        if row == 0 { text("Custom design surfaces", x, y - 22, 9.4, quiet, width: width) }
    }
}
