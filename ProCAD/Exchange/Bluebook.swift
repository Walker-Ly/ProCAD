import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

/// A drawing plate uses PDF points with positive Y up. The onscreen canvas,
/// high-resolution preview, printed sheets and PDF all share this renderer.
struct Bluebook: Sendable {
    let project: Project
    let model: Linework
    let page: DrawingPage
    let book: DrawingBook
    let layout: PaperLayout
    init(_ project: Project, model: Linework, page: DrawingPage, book: DrawingBook, canvas: PaperLayout? = nil) {
        self.project = project
        self.model = model
        self.page = page
        self.book = book
        layout = canvas ?? PaperLayout(book: book, sheet: page, model: model, project: project)
    }
    func validateExport() throws {
        try page.validate()
        try book.validate()
        try page.validatesForIssue(project)
        try check(
            layout.fits, "The selected scale clips this view. Choose Fit to sheet, a smaller scale or larger paper.")
        if !page.hidden.contains(.marks) {
            for mark in page.annotations where mark.kind.dimension {
                let (p, q, _) = mark.points(project)
                let a = layout.paper(p)
                let b = layout.paper(q)
                let axis = Point2(b.x - a.x, b.y - a.y)
                let direction: Point2
                switch mark.kind {
                case .horizontal: direction = Point2(0, 1)
                case .vertical: direction = Point2(-1, 0)
                default: direction = simd_normalize(Point2(-axis.y, axis.x))
                }
                let ends = [a, b].map {
                    CGPoint(x: $0.x + mark.offset * direction.x, y: $0.y + mark.offset * direction.y)
                }
                let safe = layout.drawing.insetBy(dx: 18, dy: 18)
                try check(
                    ends.allSatisfy(safe.contains),
                    "A dimension extends beyond the drawing frame. Reduce its offset or change the scale.")
            }
        }
        try check(
            model.showsReference || model.paths.count > 0 || !model.plants.isEmpty || page.showsTally
                || (!page.annotations.isEmpty && !page.hidden.contains(.marks)),
            "Nothing to export on " + page.number + ". Show a layer, adjust the cut or choose another view.")
    }
    func draw(_ g: CGContext, index: Int = 1, total: Int = 1, highlight: UUID? = nil) {
        let pen = SheetPen(g, plate: self)
        g.saveGState()
        if layout.panel == .zero {
            pen.box(layout.page, pen.paper)
            g.setLineJoin(.round)
        } else {
            pen.base()
        }
        g.saveGState()
        g.clip(to: layout.drawing)
        pen.renderGeometry()
        pen.reference()
        pen.symbols()
        pen.dimensions()
        if page.showsTally {
            for (i, item) in page.items.enumerated() { pen.tally(item, index: i, selected: item.id == highlight) }
        }
        if !page.hidden.contains(.marks) {
            for mark in page.annotations { pen.markup(mark, selected: mark.id == highlight) }
        }
        g.restoreGState()
        if layout.panel != .zero { pen.titleBlock(index: index, total: total) }
        g.restoreGState()
    }
    func png(longEdge: Int) throws -> Data {
        try validateExport()
        try check((800...6500).contains(longEdge), "Select a sheet image up to 6,500 pixels wide.")
        let ratio = CGFloat(longEdge) / layout.page.width
        let h = Int((layout.page.height * ratio).rounded())
        guard
            let ctx = CGContext(
                data: nil, width: longEdge, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CADFailure("Could not allocate the sheet image.") }
        ctx.scaleBy(x: ratio, y: ratio)
        draw(ctx)
        let data = NSMutableData()
        guard let image = ctx.makeImage(),
            let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw CADFailure("Unable to create a PNG.") }
        CGImageDestinationAddImage(destination, image, nil)
        try check(CGImageDestinationFinalize(destination), "Sheet image encoding failed.")
        return data as Data
    }
    static func pdf(
        _ project: Project, scene: KernelScene, book: DrawingBook, pages: [DrawingPage], token: CancelToken,
        progress: @Sendable (Int) -> Void = { _ in }
    ) throws -> Data {
        try check(!pages.isEmpty && pages.count <= 128, "Choose between 1 and 128 sheets per PDF.")
        try book.validate()
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: book.paper.size)
        let info =
            [kCGPDFContextTitle: project.name as CFString, kCGPDFContextCreator: "ProCAD · Bluebook" as CFString]
            as CFDictionary
        guard let consumer = CGDataConsumer(data: data),
            let context = CGContext(consumer: consumer, mediaBox: &box, info)
        else { throw CADFailure("Cannot create a PDF context.") }
        var closed = false
        defer { if !closed { context.closePDF() } }
        for (i, page) in pages.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool {
                let model = try Linework(project: project, scene: scene, page: page, token: token)
                let sheet = Bluebook(project, model: model, page: page, book: book)
                do { try sheet.validateExport() } catch {
                    throw CADFailure(page.number + " · " + error.localizedDescription)
                }
                context.beginPDFPage(nil)
                sheet.draw(context, index: i + 1, total: pages.count)
                context.endPDFPage()
                try check(data.length <= 160 * 1024 * 1024, "Sheet set exceeds 160 MB. Export fewer sheets together.")
            }
            progress(i + 1)
        }
        context.flush()
        // Close before creating the value-type Data copy (includes the xref).
        context.closePDF()
        closed = true
        return data as Data
    }
}

struct SheetPen {
    let ctx: CGContext
    let sheet: Bluebook
    let layout: PaperLayout
    let paper, ink, accent, light, quiet, soft, cut, guide: CGColor
    var page: DrawingPage { sheet.page }
    var model: Linework { sheet.model }
    var book: DrawingBook { sheet.book }
    var project: Project { sheet.project }
    var cyan: Bool { book.style == .blueprint }
    var color: Bool { book.style == .finish }
    var factor: Double { book.weight }
    init(_ ctx: CGContext, plate: Bluebook) {
        self.ctx = ctx
        sheet = plate
        layout = plate.layout
        func sRGB(_ hex: UInt32) -> CGColor {
            CGColor(
                srgbRed: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255,
                alpha: 1)
        }
        let blueprint = plate.book.style == .blueprint
        paper = sRGB(blueprint ? 0x0A2C55 : 0xFFFFFF)
        ink = sRGB(blueprint ? 0xF1F9FF : 0x182834)
        accent = sRGB(blueprint ? 0x85DBFF : 0x16618A)
        light = sRGB(blueprint ? 0x173D64 : 0xEFF4F5)
        quiet = sRGB(blueprint ? 0xA4C8E5 : 0x516777)
        soft = sRGB(blueprint ? 0x467398 : 0xC3D1D7)
        cut = sRGB(blueprint ? 0x82BDE2 : 0x354F60)
        guide = sRGB(blueprint ? 0x13375E : 0xF4F6F8)
    }
    func line(_ a: CGPoint, _ b: CGPoint, _ tint: CGColor, _ weight: Double = 0.7, dash: [CGFloat] = []) {
        ctx.setLineWidth(weight * factor)
        ctx.setLineDash(phase: 0, lengths: dash)
        ctx.setStrokeColor(tint)
        ctx.move(to: a)
        ctx.addLine(to: b)
        ctx.strokePath()
        if !dash.isEmpty { ctx.setLineDash(phase: 0, lengths: []) }
    }
    func rule(
        _ x: Double, _ y: Double, _ x2: Double, _ y2: Double, _ tint: CGColor, _ weight: Double = 0.7,
        dash: [CGFloat] = []
    ) {
        line(CGPoint(x: x, y: y), CGPoint(x: x2, y: y2), tint, weight, dash: dash)
    }
    func box(_ r: CGRect, _ fill: CGColor?, stroke: CGColor? = nil, weight: Double = 0.7) {
        if let fill {
            ctx.setFillColor(fill)
            ctx.fill(r)
        }
        if let stroke {
            ctx.setLineWidth(weight * factor)
            ctx.setStrokeColor(stroke)
            ctx.stroke(r)
        }
    }
    enum TypeStyle { case regular, bold, mono }
    func text(
        _ label: String, _ x: Double, _ y: Double, _ size: Double, _ tint: CGColor,
        _ font: TypeStyle = .regular, center: Bool = false, right: Bool = false, angle: Double = 0,
        width: Double = 1000, spacing: Double = 0, knockout: Bool = false
    ) {
        guard !label.isEmpty, width > 2 else { return }
        let name = font == .mono ? "Menlo-Regular" : (font == .bold ? "HelveticaNeue-Bold" : "HelveticaNeue")
        let attrs =
            [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(
                    name as CFString, size, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): tint,
                NSAttributedString.Key(kCTKernAttributeName as String): spacing,
            ] as [NSAttributedString.Key: Any]
        let content = CTLineCreateWithAttributedString(NSAttributedString(string: label, attributes: attrs))
        let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
        let line = CTLineCreateTruncatedLine(content, width, .end, token) ?? content
        let length = CTLineGetTypographicBounds(line, nil, nil, nil)
        let dx = center ? -length * 0.5 : (right ? -length : 0)
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.rotate(by: angle)
        ctx.textMatrix = .identity
        if knockout { box(CGRect(x: dx - 3, y: -size * 0.25, width: length + 6, height: size * 1.2), paper) }
        ctx.textPosition = CGPoint(x: dx, y: 0)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
    func base() {
        box(layout.page, paper)
        ctx.setLineJoin(.round)
        if cyan {
            ctx.saveGState()
            ctx.clip(to: layout.frame)
            for i in 0...Int(layout.frame.width / 12) {
                let x = layout.frame.minX + Double(i) * 12
                rule(x, layout.frame.minY, x, layout.frame.maxY, i % 5 == 0 ? light : guide, 0.42)
            }
            for i in 0...Int(layout.frame.height / 12) {
                let y = layout.frame.minY + Double(i) * 12
                rule(layout.frame.minX, y, layout.frame.maxX, y, i % 5 == 0 ? light : guide, 0.42)
            }
            ctx.restoreGState()
        }
        let frame = layout.frame
        let edge = layout.panel.minX
        box(frame, nil, stroke: ink, weight: 1.1)
        rule(frame.minX, frame.maxY - 42, edge, frame.maxY - 42, soft)
        rule(frame.minX, frame.minY + 42, edge, frame.minY + 42, soft)
        let x = frame.minX + 16
        let y = frame.maxY - 26
        text(page.number, x, y, 11, accent, .bold, width: 90, spacing: 0.5)
        text(page.kind.rawValue.uppercased(), x + 100, y, 11, ink, .bold, width: 280, spacing: 0.95)
        let location = model.level?.name ?? (project.building == nil ? "Model" : "All levels")
        let suffix = page.kind.hasCut ? "   /   " + page.kind.axis + " " + model.units.length(page.cut) : ""
        text(location + suffix, edge - 16, y, 10, quiet, .mono, right: true, width: max(184, edge - x - 410))
        let detail =
            model.showsReference
            ? "Includes plan reference" : (model.curved > 0 ? "Curved outlines use chords" : "Vector projection")
        text(detail, x, frame.minY + 17, 9, quiet, .mono)
        if page.showSwings && [.floor, .interiors].contains(page.kind) {
            text("Door arcs show assumed swings", x + 175, frame.minY + 17, 9, accent, .mono)
        }
        text("Print at 100%   /   " + book.paper.rawValue, edge - 17, frame.minY + 17, 9, quiet, .mono, right: true)
        scaleBar(center: (edge + frame.minX) * 0.5 + 32, y: frame.minY + 13)
        if page.kind.plan && page.kind != .top {
            let px = edge - 39
            let py = frame.maxY - 96
            text("N", px, py + 25, 10, ink, .bold, center: true)
            ctx.setFillColor(ink)
            ctx.beginPath()
            ctx.addLines(between: [
                CGPoint(x: px, y: py + 18), CGPoint(x: px - 7, y: py - 12), CGPoint(x: px, y: py - 6),
            ])
            ctx.closePath()
            ctx.fillPath()
            rule(px, py + 18, px + 7, py - 12, ink)
            rule(px + 7, py - 12, px, py - 6, ink)
        }
    }
    func scaleBar(center: Double, y: Double) {
        let unit = model.units == .metric ? 1000.0 : 304.8
        let wanted = 96 / (unit * layout.ratio)
        let decade = pow(10, floor(log10(max(1e-16, wanted))))
        let value = ([1.0, 2, 2.5, 5, 10].last(where: { $0 * decade <= wanted }) ?? 1) * decade
        let length = value * unit * layout.ratio
        let x = center - length / 2
        let label =
            model.units == .metric && value < 1
            ? (value * 1000).display(4) + " mm" : value.display(4) + (model.units == .metric ? " m" : " ft")
        for i in 0..<4 {
            box(
                CGRect(x: x + Double(i) * length / 4, y: y, width: length / 4, height: 4), i % 2 == 0 ? ink : paper,
                stroke: ink, weight: 0.52)
        }
        text("0", x, y + 9, 8, quiet, .mono, center: true)
        text(label, x + length, y + 9, 8, quiet, .mono, center: true)
    }
    func titleBlock(index: Int, total: Int) {
        let r = layout.panel
        let x = r.minX + 16
        let y = r.maxY
        let w = r.width - 32
        box(r, paper, stroke: ink, weight: 1.1)
        box(CGRect(x: r.minX + 0.6, y: r.maxY - 62, width: r.width - 1.2, height: 61.4), light)
        text("ProCAD", x, y - 29, 20, ink, .bold, spacing: -0.45)
        text("DRAWING SET", x, y - 46, 8, accent, .bold, spacing: 1.3)
        text("\(index) / \(total)", r.maxX - 15, y - 29, 10, quiet, .mono, right: true)
        func field(_ title: String, _ value: String, _ top: Double, _ size: Double = 12) {
            text(title.uppercased(), x, top, 8.4, quiet, .bold, spacing: 0.95)
            text(value.isEmpty ? "—" : value, x, top - 19, size, ink, .bold, width: w)
        }
        field("Project", project.name, y - 85, 16)
        field("Client", book.client, y - 130)
        field("Project no.", book.job, y - 177)
        field("Drawn by", book.author, y - 224)
        rule(r.minX, y - 261, r.maxX, y - 261, soft)
        let head = y - 283
        let materials = color && [.interiors, .roof, .floor].contains(page.kind)
        let key =
            page.kind == .site
            ? "PLANTING" : (page.kind == .grading ? "GRADE STUDY" : (materials ? "FINISH KEY" : "DRAWING KEY"))
        text(page.showsTally ? "2D TAKEOFF   /   NET" : key, x, head, 8.4, quiet, .bold, spacing: 0.9)
        if page.showsTally {
            tallyKey(x, head, w)
        } else if materials {
            finishKey(x, head, w)
        } else if page.kind == .grading {
            gradingKey(x, head, w)
        } else if page.kind == .site {
            let groups = Dictionary(
                grouping: model.plants, by: { $0.finish.name + " · " + ($0.component?.category.rawValue ?? "") })
            let rows = groups.keys.sorted()
            let capacity = max(1, Int((head - r.minY - 315) / 17))
            for (i, row) in rows.prefix(capacity).enumerated() {
                let y = head - 22 - Double(i) * 17
                text(row, x, y, 9.4, ink, width: w - 33)
                text(String(groups[row]?.count ?? 0), r.maxX - 16, y, 10, accent, .mono, right: true)
            }
            if rows.isEmpty { text("No visible plant symbols", x, head - 24, 9, quiet) }
            if rows.count > capacity {
                text("Additional species in takeoff", x, head - 39 - Double(capacity) * 17, 8.5, quiet)
            }
        } else {
            for (i, row) in ["Cut through solid", "Visible outline", "Dimension", "Center / overhead"].enumerated() {
                let yy = head - 22 - Double(i) * 20
                let tint = i == 2 ? accent : (i == 3 ? quiet : ink)
                rule(x, yy + 3, x + 26, yy + 3, tint, [2.25, 0.88, 0.62, 0.5][i], dash: i == 3 ? [5, 3] : [])
                text(row, x + 37, yy, 9.6, ink, width: w - 36)
            }
            if page.kind == .floor || page.kind == .interiors {
                let door = model.openings.filter { $0.aperture.kind == .door }.count
                let windows = model.openings.count - door
                let names =
                    "\(door) \(door == 1 ? "door" : "doors")  /  \(windows) \(windows == 1 ? "window" : "windows")"
                text(names, x, head - 109, 9, quiet, .mono, width: w)
            }
        }
        let base = r.minY
        rule(r.minX, base + 282, r.maxX, base + 282, soft)
        field("Issue", book.issue, base + 261)
        text("Verify dimensions on site.", x, base + 220, 9.6, quiet, width: w)
        text("Do not scale from a screen.", x, base + 205, 9.6, quiet, width: w)
        rule(r.minX, base + 187, r.maxX, base + 187, ink, 0.95)
        field("View", page.kind.rawValue, base + 164, 14)
        text(
            page.subtitle.isEmpty ? (model.level?.name ?? "Model coordinates") : page.subtitle, x, base + 128, 10,
            quiet, width: w)
        rule(r.minX, base + 112, r.maxX, base + 112, soft)
        text("SCALE", x, base + 94, 8.5, quiet, .bold, spacing: 1)
        text(layout.label, x, base + 75, 13, ink, .bold, width: w * 0.61)
        text("REV", r.maxX - 15, base + 94, 8.5, quiet, .bold, right: true, spacing: 1)
        text(book.revision, r.maxX - 15, base + 75, 13, ink, .bold, right: true, width: w * 0.38)
        box(CGRect(x: r.minX + 0.6, y: base + 0.6, width: r.width - 1.2, height: 56), light)
        text(page.number, x, base + 17, 27, accent, .bold, width: w, spacing: -0.45)
    }
}
