import CoreGraphics
import CoreText
import Foundation

/// Serial rendering keeps large offscreen textures bounded while the client
/// switches materials. Each preview shares ProCore data with the open model.
actor PresentationRenderer {
    private var renderer: ProVision?
    func photo(_ input: RenderInput, device: VisionDevice, width: Int = 1280) throws -> CGImage {
        try Task.checkCancellation()
        if renderer == nil { renderer = try ProVision(device: device) }
        return try renderer!.photo(input, width: width, height: width * 5 / 8)
    }
    func comparison(
        _ a: RenderInput, _ b: RenderInput, labels: [String], device: VisionDevice, costs: FinishComparison? = nil
    ) throws -> Data {
        let first = try photo(a, device: device, width: 1600)
        let second = try photo(b, device: device, width: 1600)
        return try Self.sheet(first, second, labels: labels, costs: costs)
    }

    static func sheet(_ first: CGImage, _ second: CGImage, labels: [String], costs: FinishComparison? = nil) throws
        -> Data
    {
        try check(labels.count == 2, "Name both options.")
        let extra = costs == nil ? 0 : 82
        guard
            let ctx = CGContext(
                data: nil, width: 3220, height: 1110 + extra, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CADFailure("Unable to create the comparison image.") }
        ctx.setFillColor(red: 0.072, green: 0.093, blue: 0.13, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 3220, height: 1110 + extra))
        for (i, image) in [first, second].enumerated() {
            let x = Double(i * 1620)
            ctx.draw(image, in: CGRect(x: x, y: Double(110 + extra), width: 1600, height: 1000))
            let font = CTFontCreateWithName("HelveticaNeue-Medium" as CFString, 38, nil)
            let text = NSAttributedString(
                string: (i == 0 ? "A    " : "B    ") + labels[i],
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.97, alpha: 1),
                ])
            let line = CTLineCreateWithAttributedString(text)
            ctx.textPosition = CGPoint(x: x + 44, y: Double(40 + extra))
            CTLineDraw(CTLineCreateTruncatedLine(line, 1500, .end, nil) ?? line, ctx)
        }
        if let costs {
            let legend = costs.partial ? "Priced subtotals only" : "Finish materials"
            let warning = costs.missingChanges > 0 ? " • Missing changed rates" : ""
            let subtitle =
                "\(legend)    A  \(FinishComparison.money(costs.subtotalA))    B  \(FinishComparison.money(costs.subtotalB))    Difference  \(costs.deltaText)       \(costs.legend)\(warning)    •    Labor and tax excluded"
            let font = CTFontCreateWithName("HelveticaNeue" as CFString, 32, nil)
            let text = NSAttributedString(
                string: subtitle,
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(
                        srgbRed: 0.77, green: 0.87, blue: 0.99, alpha: 1),
                ])
            let line = CTLineCreateWithAttributedString(text)
            ctx.textPosition = CGPoint(x: 44, y: 42)
            CTLineDraw(CTLineCreateTruncatedLine(line, 3130, .end, nil) ?? line, ctx)
        }
        guard let result = ctx.makeImage() else { throw CADFailure("Cannot compose the comparison.") }
        return try ProVision.png(result)
    }
}

enum PhotoQuality: Int, Sendable, CaseIterable, Identifiable {
    case live = 0
    case fine = 32
    case photo = 96
    case print = 192
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .live: "Live rendering"
        case .fine: "Ray trace · 32 samples"
        case .photo: "Ray trace · 96 samples"
        case .print: "Ray trace · 192 samples"
        }
    }
}
