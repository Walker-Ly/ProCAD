import SwiftUI

/// Resolution-independent artwork for the five template tiles.
struct TemplateIllustration: View {
    let template: ProjectTemplate

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 114, y: size.height / 100)
            func tint(_ code: Int) -> Color {
                Color(
                    red: Double(code >> 16) / 255, green: Double(code >> 8 & 255) / 255, blue: Double(code & 255) / 255)
            }
            func fill(_ path: Path, _ high: Int, _ low: Int) {
                let r = path.boundingRect
                context.fill(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [tint(high), tint(low)]),
                        startPoint: CGPoint(x: r.midX, y: r.minY), endPoint: CGPoint(x: r.maxX, y: r.maxY)),
                    style: FillStyle(eoFill: true))
            }
            func line(_ points: [Double], _ color: Int, _ width: Double = 1.2, close: Bool = false) -> Path {
                var path = Path()
                for i in stride(from: 0, to: points.count, by: 2) {
                    let p = CGPoint(x: points[i], y: points[i + 1])
                    if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                if close { path.closeSubpath() }
                if width > 0 {
                    context.stroke(
                        path, with: .color(tint(color)),
                        style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
                }
                return path
            }
            func polygon(_ points: [Double], _ high: Int, _ low: Int) {
                fill(line(points, 0, 0, close: true), high, low)
            }
            func ellipse(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ high: Int, _ low: Int) {
                fill(Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h)), high, low)
            }
            func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double, _ high: Int, _ low: Int) {
                fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: radius), high, low)
            }
            func stroke(_ points: [Double], _ color: Int, _ width: Double = 1.2) { _ = line(points, color, width) }
            let white = 0xECF8FF
            switch template {
            case .blueprint:
                context.translateBy(x: 57, y: 50)
                context.rotate(by: .degrees(-8))
                context.translateBy(x: -57, y: -50)
                box(22, 12, 70, 78, 4, 0xA3E7FF, 0x1878CD)
                box(23, 13, 68, 75, 3, 0x289FF0, 0x104AAE)
                for i in 0...8 {
                    let d = Double(i) * 7
                    stroke([28 + d, 17, 28 + d, 84], 0x439DDD, 0.5)
                    stroke([27, 21 + d, 87, 21 + d], 0x439DDD, 0.5)
                }
                stroke([49, 74, 33, 74, 33, 29, 80, 29, 80, 74, 62, 74], white, 2.5)
                stroke([33, 53, 50, 53, 50, 29], white, 2)
                stroke([80, 50, 62, 50, 62, 59], white, 2)
                stroke([49, 74, 49, 61], white, 1.4)
                var arc = Path()
                arc.addArc(
                    center: CGPoint(x: 49, y: 74), radius: 13, startAngle: .degrees(-90), endAngle: .zero,
                    clockwise: false)
                context.stroke(arc, with: .color(tint(white)), lineWidth: 0.8)
                stroke([33, 20, 33, 25, 33, 22, 80, 22, 80, 20, 80, 25], white, 0.95)
                box(15, 10, 12, 79, 6, 0xCAEDFF, 0x53AEE5)
                ellipse(15, 81, 12, 8, white, 0xA0D8FB)
                ellipse(18, 83, 6, 4, 0x165197, 0x338CD6)
            case .interior:
                polygon([12, 64, 57, 44, 103, 64, 103, 70, 57, 92, 12, 70], 0xB9794B, 0x844831)
                polygon([12, 64, 57, 43, 103, 64, 57, 86], 0xFFDC9F, 0xBF7C49)
                polygon([12, 64, 12, 25, 57, 6, 57, 44], 0xFFF1D6, 0xD8AF8C)
                polygon([57, 6, 103, 25, 103, 64, 57, 44], 0xDCAF86, 0xA47356)
                polygon([19, 30, 42, 20, 42, 43, 19, 53], 0x85C6F2, 0xE0FBFF)
                stroke([19, 53, 19, 30, 42, 20, 42, 43, 19, 53], white, 2)
                stroke([30, 26, 30, 48], white, 1.5)
                stroke([20, 41, 41, 32], white, 1.5)
                polygon([37, 65, 64, 53, 85, 64, 57, 78], 0xF5EAD2, 0xE9CEAA)
                polygon([45, 45, 63, 36, 92, 49, 92, 62, 73, 71, 45, 58], 0x3A8982, 0x154E51)
                polygon([45, 45, 63, 36, 92, 49, 73, 58], 0xBEF1D2, 0x5BB2A5)
                polygon([59, 39, 59, 28, 63, 26, 92, 39, 92, 49, 87, 51], 0x97DEBD, 0x338980)
                polygon([59, 28, 87, 41, 87, 51, 59, 39], 0x70C1AF, 0x38887F)
                polygon([69, 57, 87, 49, 92, 51, 73, 60], 0x98DCC9, 0x58B098)
                stroke([59, 52, 72, 46], 0x4EA59A)
                stroke([38, 70, 38, 61, 52, 66, 52, 76], 0x643F32, 2)
                ellipse(30, 55, 30, 14, 0xFFD698, 0xBE7445)
                ellipse(30, 53, 30, 13, 0xFFE5B7, 0xEFA867)
            case .exterior:
                polygon([6, 67, 51, 48, 109, 68, 63, 91], 0xA4CE89, 0x407C67)
                polygon([16, 43, 37, 18, 60, 47, 60, 82, 16, 65], 0xFFF9E6, 0xD7B995)
                polygon([60, 47, 99, 31, 99, 64, 60, 82], 0xD99961, 0x995434)
                for i in 0...5 {
                    let y = 50 + Double(i) * 5
                    stroke([61, y, 98, y - 17], 0xE4A272, 0.7)
                }
                polygon([22, 44, 32, 48, 32, 61, 22, 57], 0x24476A, 0x7FB4CE)
                polygon([38, 49, 51, 54, 51, 78, 38, 73], 0x964F2C, 0xB06E3D)
                polygon([67, 52, 92, 41, 92, 59, 67, 70], 0x18324B, 0x72AFD7)
                stroke([79, 46, 79, 65], 0xBFDBE1, 1.8)
                polygon([7, 43, 36, 10, 79, 1, 107, 34, 61, 54, 36, 19, 12, 47], 0x829EBA, 0x223D60)
                polygon([36, 10, 79, 1, 107, 34, 61, 51], 0x416387, 0x203B60)
                for i in 1...5 {
                    let d = Double(i)
                    stroke([36 + d * 7, 11 - d * 1.5, 61 + d * 7.5, 50 - d * 2.8], 0x6786A5, 0.9)
                }
                stroke([9, 43, 36, 12, 61, 52], 0xCCDCE5, 2.2)
            case .landscape:
                polygon([6, 58, 52, 36, 108, 58, 108, 67, 60, 92, 6, 68], 0xA67549, 0x65422C)
                polygon([6, 58, 52, 36, 108, 58, 60, 83], 0xC1EC75, 0x4CA768)
                polygon([36, 72, 61, 59, 75, 63, 49, 78], 0xF7E9CA, 0xC8B583)
                polygon([61, 59, 77, 51, 88, 55, 75, 63], 0xE8DEC1, 0xC1AB7E)
                for (x, y, s) in [(33.0, 61.0, 0.83), (56, 52, 1.0), (87, 65, 0.63)] {
                    ellipse(x - 14 * s, y - 6 * s, 29 * s, 11 * s, 0x488542, 0x548E44)
                    stroke([x, y, x, y - 17 * s], 0x805033, 4 * s)
                    ellipse(x - 16 * s, y - 43 * s, 32 * s, 32 * s, 0x69BA60, 0x1E7451)
                    ellipse(x - 10 * s, y - 48 * s, 25 * s, 28 * s, 0xC8E976, 0x439752)
                    ellipse(x - 17 * s, y - 35 * s, 19 * s, 21 * s, 0x92D363, 0x398745)
                }
            case .mechanical:
                func gear(_ y: Double) -> Path {
                    var path = Path()
                    for tooth in 0..<12 {
                        for (step, r) in [(0.0, 36.0), (0.16, 45), (0.49, 45), (0.65, 36)] {
                            let angle = (Double(tooth) + step) * Double.pi / 6
                            let p = CGPoint(x: 57 + cos(angle) * r, y: y + sin(angle) * r * 0.76)
                            if tooth == 0 && step == 0 { path.move(to: p) } else { path.addLine(to: p) }
                        }
                    }
                    path.closeSubpath()
                    path.addEllipse(in: CGRect(x: 44, y: y - 10, width: 26, height: 20))
                    return path
                }
                for i in (0...11).reversed() {
                    let y = 45 + Double(i)
                    fill(gear(y), i == 0 ? 0xE1F2FF : 0x96AEC7, i == 0 ? 0x7693B4 : 0x37495E)
                }
                context.stroke(gear(45), with: .color(tint(white)), lineWidth: 1)
                ellipse(28, 23, 58, 44, 0x2C4661, 0x7195B8)
                ellipse(32, 18, 50, 39, 0x58B6FF, 0x1151AB)
                ellipse(32, 12, 50, 38, 0xCEDFEF, 0x869EBA)
                ellipse(38, 17, 38, 28, 0x2061B6, 0x62C4FA)
                ellipse(44, 21, 26, 20, 0x15283D, 0x344D68)
            }
        }.shadow(color: .black.opacity(0.28), radius: 4, y: 4)
    }
}
