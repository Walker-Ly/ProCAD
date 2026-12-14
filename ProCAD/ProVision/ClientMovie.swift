import CoreGraphics
import CoreText
import Foundation
@preconcurrency import Metal

struct ClientMovie: Sendable {
    let route: ClientRoute
    let inputs: [RenderInput]
    let names: [String]
    let comparison: FinishComparison?
    let captioned: Bool
    var duration: Double { route.duration * Double(inputs.count) }

    func save(_ url: URL, device: VisionDevice, width: Int, progress: @escaping @Sendable (Double) -> Void) throws {
        try check([960, 1280, 1600, 1920].contains(width), "Unsupported movie width.")
        try check(
            (1...2).contains(inputs.count) && inputs.count == names.count, "Choose a design or a pair of options.")
        if inputs.count == 2 {
            try check(
                inputs[0].project.features.elementsEqual(
                    inputs[1].project.features, by: { $0.id == $1.id && $0.visible == $1.visible }),
                "Choose two finish options with the same visible geometry for a matched tour.")
        }
        let height = width * 9 / 16
        let fps: Int32 = 30
        let perTake = Int(ceil(route.duration * Double(fps)))
        let renderer = try ProVision(device: device)
        let (pass, _) = try renderer.offscreen(width: width, height: height)
        let size = CGSize(width: width, height: height)
        let label: ((Int, CGContext) -> Void)? =
            captioned
            ? { index, ctx in
                let take = index / perTake
                let t = Double(index % perTake) / Double(fps)
                let leg = route.leg(at: t)
                ribbon(ctx, size: size, title: names[take], view: leg.label, elapsed: t / route.duration, option: take)
            } : nil
        try Reel.encode(
            to: url, device: device.gpu, width: width, height: height, frames: perTake * inputs.count,
            fps: fps, rate: width * 8250,
            draw: { index, texture in
                var frame = inputs[index / perTake]
                let pose = route.pose(at: Double(index % perTake) / Double(fps))
                frame.settings.camera = .walking(pose, level: route.plan.eyeLevel(at: pose.position))
                frame.settings.style = .photograph
                frame.settings.grid = false
                frame.interactive = false
                frame.selection = nil
                if device.samples > 1 {
                    pass.colorAttachments[0].resolveTexture = texture
                } else {
                    pass.colorAttachments[0].texture = texture
                }
                defer {
                    if device.samples > 1 {
                        pass.colorAttachments[0].resolveTexture = nil
                    } else {
                        pass.colorAttachments[0].texture = nil
                    }
                }
                let command = try renderer.render(frame, pass: pass, size: size)
                command.waitUntilCompleted()
                if let error = command.error { throw error }
            }, caption: label, report: progress)
    }
    private func ribbon(_ ctx: CGContext, size: CGSize, title: String, view: String, elapsed: Double, option: Int) {
        let factor = size.width / 1600
        ctx.scaleBy(x: factor, y: factor)
        func line(
            _ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ max: CGFloat, _ bold: Bool, _ color: CGColor,
            right: Bool = false
        ) {
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
            let full = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            let clipped = CTLineCreateTruncatedLine(full, max, .end, ellipsis) ?? full
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: x - (right ? CTLineGetTypographicBounds(clipped, nil, nil, nil) : 0), y: y)
            CTLineDraw(clipped, ctx)
        }
        let white = CGColor(gray: 1, alpha: 1)
        let secondary = CGColor(srgbRed: 0.77, green: 0.84, blue: 0.91, alpha: 1)
        let green = CGColor(srgbRed: 0.69, green: 0.94, blue: 0.43, alpha: 1)
        ctx.setFillColor(red: 0.026, green: 0.052, blue: 0.088, alpha: 0.9)
        ctx.addPath(
            CGPath(
                roundedRect: CGRect(x: 44, y: 35, width: 1512, height: 106), cornerWidth: 18, cornerHeight: 18,
                transform: nil))
        ctx.fillPath()
        let id = inputs.count == 1 ? "" : (option == 0 ? "A   /   " : "B   /   ")
        line(id + title, 74, 101, 21, 710, true, green)
        line(view, 74, 61, 29, 735, true, white)
        if let c = comparison {
            let amount = option == 0 ? c.subtotalA : c.subtotalB
            let suffix = c.partial ? "  ·  priced subset" : ""
            let delta = option == 0 ? "" : "     /     B − A   " + c.deltaText
            let total = c.lines.isEmpty ? "No finish quantities" : FinishComparison.money(amount) + delta
            line(total, 1524, 101, 24, 665, true, white, right: true)
            line(
                c.legend + suffix + "  ·  finishes only, excludes labor and tax", 1524, 62, 17.2, 680, false, secondary,
                right: true)
        } else {
            line(inputs[option].project.name, 1524, 99, 23, 650, true, white, right: true)
            line("ProCAD   /   Client walkthrough", 1524, 62, 19, 665, false, secondary, right: true)
        }
        ctx.setFillColor(green)
        ctx.fill(CGRect(x: 62, y: 35, width: 1476 * min(1, max(0, elapsed)), height: 3))
    }
}
