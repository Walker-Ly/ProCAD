import CoreGraphics
import CoreText
import Foundation

/// A client-facing review uses the same finish lines and amounts as the
/// working estimate. Without price disclosure, no rate, subtotal or price
/// provenance is written to the file or to its metadata.
struct Selections: Sendable {
    let project: Project
    let labels: [String]
    let quote: FinishComparison
    let costs: Bool

    func pdf(images: [CGImage]) throws -> Data {
        try check(images.count == 2 && labels.count == 2, "Capture two options from the same viewpoint.")
        try check(quote.lines.count <= 1400, "Narrow the comparison to 1,400 or fewer finish lines for a PDF.")
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 792, height: 612)
        guard let consumer = CGDataConsumer(data: data),
            let ctx = CGContext(consumer: consumer, mediaBox: &page, nil)
        else { throw CADFailure("The review PDF could not be created.") }
        let ink = CGColor(srgbRed: 0.069, green: 0.12, blue: 0.17, alpha: 1)
        let mute = CGColor(srgbRed: 0.30, green: 0.38, blue: 0.44, alpha: 1)
        let teal = CGColor(srgbRed: 0.008, green: 0.37, blue: 0.36, alpha: 1)
        let lime = CGColor(srgbRed: 0.71, green: 0.97, blue: 0.19, alpha: 1)
        let white = CGColor(gray: 1, alpha: 1)
        let pale = CGColor(srgbRed: 0.94, green: 0.96, blue: 0.965, alpha: 1)
        let rule = CGColor(srgbRed: 0.79, green: 0.84, blue: 0.86, alpha: 1)
        let amber = CGColor(srgbRed: 0.64, green: 0.28, blue: 0.05, alpha: 1)
        let rows = 13
        let total = 1 + (quote.lines.count + rows - 1) / rows
        let price = costs && !quote.lines.isEmpty
        let samples = SheetMaterials(project: project)
        var numericOverflow = false
        func text(
            _ string: String, _ x: Double, _ y: Double, _ size: Double, _ color: CGColor,
            bold: Bool = false, right: Bool = false, width: Double = 715, numeric: Bool = false
        ) {
            let family = bold ? "HelveticaNeue-Bold" : "HelveticaNeue"
            let font = CTFontCreateWithName(family as CFString, size, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
            func make(_ s: String) -> CTLine {
                CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
            }
            let full = make(string)
            let line = numeric ? full : (CTLineCreateTruncatedLine(full, width, .end, make("…")) ?? full)
            let length = CTLineGetTypographicBounds(line, nil, nil, nil)
            let k = length > width ? width / length : 1
            if numeric && size * k < 6 { numericOverflow = true }
            ctx.saveGState()
            ctx.translateBy(x: x, y: y)
            ctx.scaleBy(x: k, y: k)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: right ? -length : 0, y: 0)
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }
        func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ color: CGColor) {
            ctx.setFillColor(color)
            ctx.fill(CGRect(x: x, y: y, width: w, height: h))
        }
        func start(_ n: Int, _ tag: String) {
            ctx.beginPDFPage(nil)
            rect(0, 0, 792, 612, white)
            rect(0, 558, 792, 54, ink)
            rect(33, 573, 4, 24, lime)
            text("ProCAD", 46, 580, 14, white, bold: true)
            text("SELECTIONS    /    " + tag, 145, 581, 10, white, bold: true, width: 386)
            text(String(format: "%02d    /    %02d", n, total), 759, 581, 10, white, bold: true, right: true)
            rect(33, 43, 726, 0.75, rule)
            text(project.name, 33, 23, 9, mute, bold: true, width: 270)
            text(
                price
                    ? "Finish materials only   /   Labor and tax excluded   /   USD"
                    : "Design review   /   Verify finishes against physical samples",
                759, 23, 9, mute, right: true, width: 429)
        }
        start(1, "DESIGN REVIEW")
        text(project.name, 33, 511, 27, ink, bold: true, width: 530)
        let job = project.sheets.job
        text(job, 759, 514, 12, mute, right: true, width: 175)
        for i in 0...1 {
            let x = i == 0 ? 33.0 : 405.0
            rect(x, 466, 25, 23, i == 0 ? ink : teal)
            text(i == 0 ? "A" : "B", x + 8, 472, 12, white, bold: true)
            text(labels[i], x + 35, 471, 15, ink, bold: true, width: 318)
            let area = CGRect(x: x, y: 231, width: 354, height: 221.25)
            let image = images[i]
            let scale = min(area.width / Double(image.width), area.height / Double(image.height))
            let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
            rect(x, 231, 354, 221.25, pale)
            ctx.draw(
                image,
                in: CGRect(
                    x: area.midX - size.width * 0.5, y: area.midY - size.height * 0.5, width: size.width,
                    height: size.height))
        }
        if price {
            rect(33, 137, 726, 76, pale)
            let names = [
                "A   /   " + (quote.missingA > 0 ? "PRICED SUBTOTAL" : "MATERIALS"),
                "B   /   " + (quote.missingB > 0 ? "PRICED SUBTOTAL" : "MATERIALS"), "DIFFERENCE   /   B − A",
            ]
            let values = [
                FinishComparison.money(quote.subtotalA), FinishComparison.money(quote.subtotalB), quote.deltaText,
            ]
            for i in 0...2 {
                let x = 51 + Double(i) * 240
                text(names[i], x, 190, 9, mute, bold: true)
                text(values[i], x, 154, 22, i == 2 ? teal : ink, bold: true, width: 209, numeric: true)
            }
            var basis =
                quote.exampleCount > 0
                ? "Illustrative USD amounts use fictional example rates. Replace them with supplier prices before estimating a job."
                : "The comparison uses entered unit prices for the modeled finish scope."
            if quote.partial { basis += " Unpriced lines are omitted from subtotals." }
            text(basis, 33, 114, 9.8, quote.exampleCount > 0 || quote.partial ? amber : mute, bold: true)
            let note =
                quote.missingChanges > 0
                ? "A numeric difference requires prices for \(quote.missingChanges) changed line(s)."
                : "Confirm quantities, waste and availability before ordering."
            text(note, 33, 96, 10, mute)
        } else {
            text("Finish selection", 33, 184, 17, ink, bold: true)
            text(
                "Compare the two configurations under the same lighting. Verify colors, grain and scale with physical samples.",
                33, 158, 11, mute)
            if !quote.lines.isEmpty {
                text("See the following pages for the modeled finish quantities.", 33, 132, 11, mute)
            }
        }
        text("Preferred option", 33, 65, 10, mute, bold: true)
        rect(121, 64, 105, 0.65, rule)
        text("Reviewed by", 257, 65, 10, mute, bold: true)
        rect(328, 64, 244, 0.65, rule)
        text("Date", 604, 65, 10, mute, bold: true)
        rect(639, 64, 120, 0.65, rule)
        ctx.endPDFPage()
        for sheet in 0..<(total - 1) {
            try Task.checkCancellation()
            start(sheet + 2, "FINISH SCHEDULE")
            text("A    " + labels[0], 33, 525, 13, ink, bold: true, width: 344)
            text("B    " + labels[1], 405, 525, 13, teal, bold: true, width: 348)
            rect(33, 488, 726, 24, pale)
            let positions: [Double] = price ? [266, 335, 386, 470, 514, 588, 663, 754] : [416, 590, 750]
            let columns =
                price
                ? ["Qty A", "Qty B", "Unit", "Rate", "Extra", "A", "B", "B − A"] : ["Quantity A", "Quantity B", "Unit"]
            text("Finish and scope", 41, 496, 9, mute, bold: true)
            for (i, name) in columns.enumerated() { text(name, positions[i], 496, 9, mute, bold: true, right: true) }
            let end = min(quote.lines.count, (sheet + 1) * rows)
            for i in (sheet * rows)..<end {
                let item = quote.lines[i]
                let y = 470 - Double(i % rows) * 30
                let f = item.finish
                let tint = CGColor(srgbRed: CGFloat(f.rgb.x), green: CGFloat(f.rgb.y), blue: CGFloat(f.rgb.z), alpha: 1)
                rect(41, y - 9, 20, 20, tint)
                if let tile = samples.image(for: f) {
                    ctx.saveGState()
                    ctx.setAlpha(f.sampleID == nil ? 0.51 : 1)
                    ctx.draw(tile, in: CGRect(x: 41, y: y - 9, width: 20, height: 20))
                    ctx.restoreGState()
                }
                let maxWidth = price ? 137.0 : 250
                text(f.name, 69, y + 1, 10, ink, bold: true, width: maxWidth)
                text(item.key.category.rawValue, 69, y - 10, 8.8, mute, width: maxWidth)
                let base = [item.quantityA.display(4), item.quantityB.display(4), item.symbol]
                let rate = item.displayedRate.map { "$" + $0.display(5) } ?? "Unpriced"
                let fields =
                    price
                    ? base + [
                        rate, item.waste.display(2) + "%", FinishComparison.money(item.amountA),
                        FinishComparison.money(item.amountB), FinishComparison.money(item.change, signed: true),
                    ] : base
                for (j, value) in fields.enumerated() {
                    let w = positions[j] - (j == 0 ? maxWidth + 69 : positions[j - 1]) - 6
                    text(
                        value, positions[j], j == 3 ? y + 1 : y - 3, 9.7, j == 7 && item.changed ? teal : ink,
                        bold: j == 7, right: true, width: w, numeric: true)
                }
                if price {
                    text(
                        item.source.rawValue, positions[3], y - 10, 8.3, item.source == .entered ? mute : amber,
                        right: true, width: 68)
                }
                rect(33, y - 15, 726, 0.44, rule)
            }
            let scope =
                quote.usesSlab
                ? "Includes full slab tops where flooring is absent." : "Flooring quantities use modeled finish areas."
            text(
                scope
                    + "  \(quote.omitted) non-finish bodies excluded. Quantities cover visible components across levels.",
                33, 75, 9, mute)
            text(
                price
                    ? "The extra percentage is the allowance added to each line. Unit conversions use unrounded figures. Extended amounts round to cents."
                    : "Check materials, lead times and final dimensions against supplier information before ordering.",
                33, 58, 9, mute)
            ctx.endPDFPage()
        }
        ctx.closePDF()
        try check(!numericOverflow, "A value is too large to display legibly on this page. Export the detailed CSV.")
        return data as Data
    }
}
