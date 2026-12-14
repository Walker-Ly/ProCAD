import AppKit
import SwiftUI
import simd

struct DrawingViewport: NSViewRepresentable {
    @ObservedObject var draft: DraftingSession
    @ObservedObject var studio: Studio
    func makeNSView(context: Context) -> DrawingBoard { DrawingBoard(draft) }
    func updateNSView(_ board: DrawingBoard, context: Context) { board.sync(plate: draft.plate) }
}

/// Native, resolution-independent drafting surface. Only the hovered overlay
/// is transient. Grid steps and snap radii are converted back through the
/// paper transform, so they never depend on backing scale or monitor DPI.
@MainActor final class DrawingBoard: NSView {
    let draft: DraftingSession
    private var sheet: Bluebook?
    private var printable: Bluebook?
    private var framing: Int?
    private var center = Point2.zero
    private var denominator = 100.0
    private var lastBounds = CGSize.zero
    private var base: CGImage?
    private var painted: UUID?
    private var pressure: DispatchSourceMemoryPressure?
    private var tracking: NSTrackingArea?
    private var cursor: DraftPin?
    private var dragging = false
    private var spaceDown = false
    private var anchor = CGPoint.zero
    private var dragOffset = Point2.zero
    private var queued: DraftPin?
    private var downWithShift = false
    init(_ session: DraftingSession) {
        draft = session
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityLabel("Drawing board. Click to select or place, scroll to zoom, right-drag to pan.")
    }
    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        pressure?.cancel()
        pressure = nil
        guard window != nil else {
            base = nil
            return
        }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in self?.base = nil }
        source.resume()
        pressure = source
    }
    func sync(plate: Bluebook?) {
        if let plate, sheet?.page.id != plate.page.id {
            cursor = nil
            queued = nil
            framing = nil
        }
        if plate == nil && draft.live && draft.failure == nil { return }
        printable = plate
        refreshLayout()
    }
    override func layout() {
        super.layout()
        if lastBounds != bounds.size {
            lastBounds = bounds.size
            if draft.pending.isEmpty && draft.zoom == 1 && draft.offsetXY == .zero { framing = nil }
            refreshLayout()
        }
    }
    private func refreshLayout() {
        var plate = printable
        if draft.live, let source = printable, bounds.width > 1, bounds.height > 1 {
            if framing != draft.framing {
                center = source.layout.center
                let m = source.model
                var span = m.hi - m.lo
                if m.showsReference, let ref = source.project.tracing { span = simd_max(span, ref.upper - ref.lower) }
                if m.count == 0 && !m.showsReference { span = Point2(11600, 8500) }
                for mark in source.page.annotations {
                    let (a, b, _) = mark.points(source.project)
                    let radius = mark.kind == .circle ? simd_distance(a, b) : 0
                    span = simd_max(
                        span, simd_max(simd_abs(a - center) + Point2(repeating: radius), simd_abs(b - center)) * 2)
                }
                for item in source.page.items {
                    for p in item.path.points { span = simd_max(span, simd_abs(p - center) * 2) }
                }
                denominator = max(0.01, max(span.x / bounds.width, span.y / bounds.height) * 1.4 * 72 / 25.4)
                framing = draft.framing
            }
            let k = draft.zoom
            let layout = PaperLayout(
                board: CGSize(width: bounds.width / k, height: bounds.height / k),
                center: center - draft.offsetXY * (denominator * 25.4 / (72 * k)), denominator: denominator,
                units: source.project.units)
            plate = Bluebook(source.project, model: source.model, page: source.page, book: source.book, canvas: layout)
        } else {
            framing = nil
        }
        if sheet?.model !== plate?.model || sheet?.book != plate?.book || sheet?.page != plate?.page
            || sheet?.project.tracing?.opacity != plate?.project.tracing?.opacity || painted != draft.chosen
            || sheet?.layout.center != plate?.layout.center || sheet?.layout.denominator != plate?.layout.denominator
            || sheet?.layout.page != plate?.layout.page
        {
            base = nil
        }
        sheet = plate
        needsDisplay = true
    }
    private func plate(_ sheet: Bluebook, in ctx: CGContext) {
        // Only cache a presentation-size sheet. At deep zoom draw vectors
        // directly to avoid allocating a huge bitmap for the unseen paper.
        let k = scale * (window?.backingScaleFactor ?? 1)
        let w = Int(ceil(sheet.layout.page.width * k))
        let h = Int(ceil(sheet.layout.page.height * k))
        guard w > 0 && h > 0 && w * h <= 4_500_000 else {
            base = nil
            sheet.draw(ctx, highlight: draft.chosen)
            return
        }
        if base?.width != w || base?.height != h {
            guard
                let layer = CGContext(
                    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else {
                sheet.draw(ctx, highlight: draft.chosen)
                return
            }
            layer.scaleBy(x: Double(w) / sheet.layout.page.width, y: Double(h) / sheet.layout.page.height)
            sheet.draw(layer, highlight: draft.chosen)
            base = layer.makeImage()
            painted = draft.chosen
        }
        if let base { ctx.draw(base, in: sheet.layout.page) } else { sheet.draw(ctx, highlight: draft.chosen) }
    }
    private var scale: Double {
        if draft.live { return draft.zoom }
        guard let sheet else { return 1 }
        let size = sheet.layout.page.size
        return max(0.001, min((bounds.width - 40) / size.width, (bounds.height - 38) / size.height) * draft.zoom)
    }
    private var origin: Point2 {
        if draft.live { return .zero }
        let size = sheet?.layout.page.size ?? .zero
        return Point2((bounds.width - size.width * scale) / 2, (bounds.height - size.height * scale) / 2)
            + draft.offsetXY
    }
    private var precision: Double { 9 / max(1e-12, scale * (sheet?.layout.ratio ?? 1)) }
    func screen(_ p: Point2) -> CGPoint {
        guard let sheet else { return .zero }
        let onPaper = sheet.layout.paper(p)
        let offset = origin
        return CGPoint(x: offset.x + onPaper.x * scale, y: offset.y + onPaper.y * scale)
    }
    private func pageLocation(_ location: CGPoint) -> CGPoint {
        let q = (Point2(location.x, location.y) - origin) / scale
        return CGPoint(x: q.x, y: q.y)
    }
    func world(_ q: CGPoint) -> Point2? {
        guard let sheet else { return nil }
        let pt = pageLocation(q)
        guard sheet.layout.drawing.contains(pt) else { return nil }
        return sheet.layout.world(pt)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.setFillColor(CGColor(srgbRed: 0.052, green: 0.066, blue: 0.086, alpha: 1))
        ctx.fill(bounds)
        guard let sheet else { return }
        ctx.saveGState()
        let k = scale
        let offset = origin
        ctx.translateBy(x: offset.x, y: offset.y)
        ctx.scaleBy(x: k, y: k)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -4), blur: 11, color: CGColor(gray: 0, alpha: 0.64))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(sheet.layout.page)
        ctx.restoreGState()
        plate(sheet, in: ctx)
        ctx.clip(to: sheet.layout.drawing)
        if draft.gridVisible && draft.grid > 0 {
            let rect = sheet.layout.drawing
            var step = draft.grid * sheet.layout.ratio
            while step * k < 12 { step *= 2 }
            let zero = sheet.layout.paper(.zero)
            let x0 = zero.x + floor((rect.minX - zero.x) / step) * step
            let y0 = zero.y + floor((rect.minY - zero.y) / step) * step
            if draft.live {
                ctx.setLineWidth(0.7 / k)
                ctx.setStrokeColor(CGColor(srgbRed: 0.26, green: 0.64, blue: 0.92, alpha: 0.14))
                let major = 5 * step
                for x in stride(
                    from: zero.x + floor((rect.minX - zero.x) / major) * major, through: rect.maxX, by: major)
                {
                    ctx.move(to: CGPoint(x: x, y: rect.minY))
                    ctx.addLine(to: CGPoint(x: x, y: rect.maxY))
                }
                for y in stride(
                    from: zero.y + floor((rect.minY - zero.y) / major) * major, through: rect.maxY, by: major)
                {
                    ctx.move(to: CGPoint(x: rect.minX, y: y))
                    ctx.addLine(to: CGPoint(x: rect.maxX, y: y))
                }
                ctx.strokePath()
            }
            ctx.setFillColor(CGColor(srgbRed: 0.29, green: 0.68, blue: 0.94, alpha: draft.live ? 0.31 : 0.57))
            let length = (draft.live ? 1.5 : 1.9) / k
            for x in stride(from: x0, through: rect.maxX, by: step) {
                for y in stride(from: y0, through: rect.maxY, by: step) {
                    ctx.fill(CGRect(x: x - length / 2, y: y - length / 2, width: length, height: length))
                }
            }
        }
        let ink = CGColor(srgbRed: 0.02, green: 0.58, blue: 0.98, alpha: 1)
        if let part = draft.studio.selection?.id, draft.tool == .select {
            ctx.setFillColor(ink.copy(alpha: 0.32)!)
            for path in sheet.model.paths
            where (path.kind == 0 || path.kind == 2) && sheet.model.catalog[Int(path.body)].id == part {
                let points = sheet.model.vertices(path).map {
                    sheet.layout.paper(Point2($0.x, sheet.page.kind == .ceiling ? -$0.y : $0.y))
                }
                ctx.addLines(between: points)
                ctx.closePath()
            }
            ctx.fillPath()
            if let f = sheet.model.plants.first(where: { $0.id == part }) {
                let p = sheet.layout.paper(f.xy)
                let r = f.size.x * sheet.layout.ratio / 2
                ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            }
        }
        if let item = draft.selectedItem, sheet.page.showsTally, item.path.points.indices.contains(draft.vertex) {
            let p = sheet.layout.paper(item.path.points[draft.vertex])
            let r = 8 / k
            ctx.setLineWidth(2 / k)
            ctx.setStrokeColor(ink)
            ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            if draft.moveVertex, let cursor {
                var positions = item.path.points.map(sheet.layout.paper)
                positions[draft.vertex] = sheet.layout.paper(cursor.position)
                if item.path.kind != .count {
                    ctx.saveGState()
                    ctx.setLineDash(phase: 0, lengths: [4 / k, 3 / k])
                    ctx.addLines(between: positions)
                    if item.path.kind == .region { ctx.closePath() }
                    ctx.strokePath()
                    ctx.restoreGState()
                } else {
                    SheetPen(ctx, plate: sheet).station(at: positions[draft.vertex], symbol: item.symbol, tint: ink)
                }
            }
        }
        if draft.tool != .select && draft.tool != .pan || draft.relocate != nil || draft.roomLocation != nil
            || draft.moveVertex
        {
            var points = draft.pending
            if let cursor { points.append(cursor) }
            let positions = points.map { sheet.layout.paper($0.position) }
            if let cursor { drawPlacement(cursor.position, sheet: sheet, ctx: ctx, scale: k) }
            if draft.tool.measurement == .count {
                let pen = SheetPen(ctx, plate: sheet)
                for p in positions { pen.station(at: p, symbol: draft.itemSymbol, tint: ink) }
            } else if positions.count > 1 && draft.tool != .room && draft.tool != .wall {
                if let kind = draft.tool.mark, let x = points.first, let y = points.last {
                    let mark = DraftMark(
                        kind: kind, a: x, b: y, text: draft.literal, offset: draft.offset, dashed: draft.dashed)
                    SheetPen(ctx, plate: sheet).markup(mark, selected: true)
                } else {
                    ctx.setStrokeColor(ink)
                    ctx.setLineWidth(1.7 / k)
                    ctx.addLines(between: positions)
                    if draft.tool.fillsBoundary {
                        ctx.closePath()
                        ctx.setFillColor(ink.copy(alpha: 0.13)!)
                        ctx.drawPath(using: .fillStroke)
                    } else {
                        ctx.strokePath()
                    }
                }
            }
            if let cursor {
                let p = sheet.layout.paper(cursor.position)
                let tint = cursor.body == nil ? ink : CGColor(srgbRed: 0.1, green: 0.8, blue: 0.54, alpha: 1)
                ctx.setStrokeColor(tint)
                ctx.setLineWidth(1.6 / k)
                let radius = 5.4 / k
                ctx.stroke(CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
                if case .plant = draft.tool {
                    let r = draft.thickness * sheet.layout.ratio * 0.5
                    if r > 0 { ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)) }
                }
                for d in [Point2(1, 0), Point2(0, 1)] {
                    ctx.move(to: CGPoint(x: p.x - 2.7 * radius * d.x, y: p.y - 2.7 * radius * d.y))
                    ctx.addLine(to: CGPoint(x: p.x + 2.7 * radius * d.x, y: p.y + 2.7 * radius * d.y))
                }
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
            owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func cursorUpdate(with event: NSEvent) {
        if spaceDown || draft.tool == .pan {
            NSCursor.openHand.set()
        } else if draft.tool == .select && draft.relocate == nil && !draft.moveVertex && draft.roomLocation == nil {
            NSCursor.arrow.set()
        } else {
            NSCursor.crosshair.set()
        }
    }
    private func hover(_ p: CGPoint, shifted: Bool) {
        let previous = cursor
        cursor = world(p).map { draft.resolve($0, radius: precision, shift: shifted) }
        if draft.live && draft.tool.placement && previous != cursor { draft.previewPlacement(at: cursor?.position) }
        if let cursor { draft.pointer.position = cursor.position }
        if draft.tool != .select || draft.relocate != nil || draft.roomLocation != nil || draft.moveVertex {
            needsDisplay = true
        }
    }
    private func local(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
    override func mouseMoved(with e: NSEvent) { hover(local(e), shifted: e.modifierFlags.contains(.shift)) }
    override func mouseExited(with e: NSEvent) {
        cursor = nil
        draft.preview.clear()
        needsDisplay = true
        NSCursor.arrow.set()
    }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        if spaceDown || draft.tool == .pan {
            panStart(e)
            return
        }
        let q = local(e)
        downWithShift = e.modifierFlags.contains(.shift)
        anchor = q
        hover(q, shifted: downWithShift)
        queued = cursor
    }
    override func mouseDragged(with e: NSEvent) {
        if dragging {
            panMove(e)
            return
        }
        let q = local(e)
        if !bounds.contains(q) {
            draft.preview.clear()
            cursor = nil
            needsDisplay = true
            return
        }
        if let p = queued, hypot(q.x - anchor.x, q.y - anchor.y) > 5 && draft.pending.isEmpty && draft.relocate == nil {
            let canDrag =
                draft.tool == .wall || draft.tool == .room || (draft.tool.mark != nil && draft.tool.mark != .note)
            if canDrag {
                queued = nil
                draft.pick(p, precision: precision)
            }
        }
        hover(q, shifted: e.modifierFlags.contains(.shift))
    }
    override func mouseUp(with e: NSEvent) {
        if dragging {
            panEnd()
            return
        }
        hover(local(e), shifted: e.modifierFlags.contains(.shift) || downWithShift)
        defer {
            queued = nil
            downWithShift = false
        }
        if bounds.contains(local(e)), let p = cursor {
            draft.pick(p, precision: precision, doubleClick: e.clickCount >= 2)
        }
    }
    private func panStart(_ e: NSEvent) {
        anchor = local(e)
        dragOffset = draft.offsetXY
        dragging = true
        NSCursor.closedHand.set()
    }
    private func panMove(_ e: NSEvent) {
        guard dragging else { return }
        let q = local(e)
        draft.offsetXY = dragOffset + Point2(q.x - anchor.x, q.y - anchor.y)
        needsDisplay = true
    }
    private func panEnd() {
        dragging = false
        NSCursor.openHand.set()
    }
    override func rightMouseDown(with e: NSEvent) { panStart(e) }
    override func rightMouseDragged(with e: NSEvent) { panMove(e) }
    override func rightMouseUp(with e: NSEvent) { panEnd() }
    override func otherMouseDown(with e: NSEvent) { panStart(e) }
    override func otherMouseDragged(with e: NSEvent) { panMove(e) }
    override func otherMouseUp(with e: NSEvent) { panEnd() }
    private func zoom(_ factor: Double, at point: CGPoint) {
        let new = max(0.42, min(18, draft.zoom * factor))
        let p = Point2(point.x - bounds.midX, point.y - bounds.midY)
        draft.offsetXY = p + (draft.offsetXY - p) * (new / draft.zoom)
        draft.zoom = new
        if draft.live { refreshLayout() }
        hover(point, shifted: false)
    }
    override func magnify(with e: NSEvent) { zoom(1 + e.magnification, at: local(e)) }
    override func scrollWheel(with e: NSEvent) {
        if e.hasPreciseScrollingDeltas && !e.modifierFlags.contains(.command) {
            draft.offsetXY += Point2(e.scrollingDeltaX, -e.scrollingDeltaY)
            hover(local(e), shifted: false)
        } else {
            zoom(exp(Double(e.scrollingDeltaY) * (e.hasPreciseScrollingDeltas ? 0.013 : 0.082)), at: local(e))
        }
    }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53: draft.cancel()
        case 36, 76: draft.closeSurface()
        case 51, 117:
            if !draft.pending.isEmpty {
                draft.pending.removeLast()
                draft.preview.clear()
            } else if draft.chosen != nil {
                draft.removeMark()
            } else if draft.tool == .select {
                draft.studio.remove()
            }
        case 49:
            spaceDown = true
            NSCursor.openHand.set()
        default:
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "f": draft.fit()
            case "l": draft.activate(.mark(.line))
            case "d": draft.activate(.mark(.dimension))
            case "w": draft.activate(.wall)
            case "a": draft.activate(.measure(.region))
            case "u": draft.activate(.measure(.run))
            case "c": draft.activate(.measure(.count))
            case "r":
                if case .fixture = draft.tool {
                    draft.rotation = (draft.rotation + 90).truncatingRemainder(dividingBy: 360)
                    draft.previewPlacement(at: cursor?.position)
                    needsDisplay = true
                } else {
                    draft.activate(.mark(.rectangle))
                }
            case "t": draft.activate(.mark(.note))
            default: super.keyDown(with: e)
            }
        }
    }
    override func keyUp(with e: NSEvent) {
        if e.keyCode == 49 {
            spaceDown = false
            cursorUpdate(with: e)
        } else {
            super.keyUp(with: e)
        }
    }
    override func resignFirstResponder() -> Bool {
        spaceDown = false
        dragging = false
        return super.resignFirstResponder()
    }
}
