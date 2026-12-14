import CoreGraphics
import CoreText
import Foundation
import MetalKit
import simd

/// All world coordinates in this short sequence are metres. No launch geometry
/// enters ProCore, the document, the takeoff or the user's undo history.
enum Skyline {
    static let duration: Double = 7.4

    struct Block {
        let footprint, levels, style: SIMD4<Float>
    }

    struct Flight {
        let eye, right, up, forward, sun, reveal: SIMD4<Float>
    }

    static func avenue(_ y: Float) -> Float {
        17 * sin(y * 0.008 - 0.4) + 11 * sin(y * 0.014)
    }

    static func camera(time: Double, width: Int, height: Int) -> Flight {
        let t = Float(max(0, min(duration, time)))
        func ease(_ a: Float, _ b: Float, _ x: Float) -> Float {
            let u = min(1, max(0, (x - a) / (b - a)))
            return u * u * (3 - 2 * u)
        }
        // Dive from the rooftops, pass through the skybridges and pull up
        // into the crown. Ease out both pitch and speed before the paper rolls.
        let s = min(t / 5.1, 1)
        let travel = s < 0.80 ? s : s - (s - 0.80) * (s - 0.80) * 2.5
        let y = -200 + 933 * travel
        let x = avenue(y) + 5.8 * sin(s * 14 - 0.74)
        let dive = ease(0, 0.436, s)
        let lift = ease(0.565, 0.935, s)
        let z: Float = 173 - 163 * dive + 217 * lift
        let pitch = -0.48 + 0.51 * ease(0.015, 0.426, s) + 0.25 * ease(0.53, 0.708, s) - 0.445 * ease(0.725, 0.99, s)
        let yaw = atan2(avenue(y + 64) - x, 64) * (1 - 0.64 * lift)
        let roll = 0.145 * sin(s * 15.34 - 1.08) * (1 - lift) - 0.06 * sin(s * 28.3)
        let forward = SIMD3(sin(yaw) * cos(pitch), cos(yaw) * cos(pitch), sin(pitch))
        let horizontal = normalize(cross(forward, SIMD3(0, 0, 1)))
        let vertical = cross(horizontal, forward)
        let right = horizontal * cos(roll) + vertical * sin(roll)
        let up = cross(right, forward)
        let speed: Float = (0.72 + 0.53 * dive) * (1 - ease(0.70, 0.98, s))
        let fov = 0.59 + 0.067 * dive - 0.14 * lift
        return Flight(
            eye: SIMD4(x, y, z, t), right: SIMD4(right, fov), up: SIMD4(up, Float(width) / Float(height)),
            forward: SIMD4(forward, s), sun: SIMD4(normalize(SIMD3<Float>(0.03, 1, 0.105)), ease(4.06, 4.85, t)),
            reveal: SIMD4(-0.20 + 1.32 * ease(4.55, 6.22, t), speed, Float(width), Float(height)))
    }

    static func city() -> [Block] {
        var seed: UInt64 = 0x0739_2601_871b_a766
        func random() -> Float {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Float(seed >> 40) / 16_777_216
        }
        var towers = [Block]()
        towers.reserveCapacity(2300)
        for row in -4...25 {
            let y = Float(row * 72 + 18)
            for side: Float in [-1, 1] {
                for i in 0..<(row > 7 ? 14 : 8) {
                    let x = avenue(y) + side * (48 + Float(i * 62) + 3 * random())
                    let w = 16 + 9 * random()
                    let d = 17 + 9 * random()
                    let landmark = (row == 10 && side < 0 && i == 1) || (row == 12 && side > 0 && i == 2)
                    let district: Float = row < 0 ? 0.58 : (row > 6 ? 1.25 : 0.9)
                    let height = landmark ? 340 : (31 + 170 * random() * random()) * district
                    let portal = (row == 3 || row == 4) && i == 0
                    let h = portal ? max(height, 83) : (i == 0 && row > 5 ? min(height, 138) : height)
                    let r = random()
                    let kind = Float(Int(random() * 4))
                    let angle = (random() - 0.5) * (i == 0 ? 0.16 : 0.44)
                    let inset = 1.1 + random() * 6
                    let start = (y + 200) / 183 - 1.57 + (random() - 0.5) * 1.06
                    let delay = portal ? 0.12 : (i > 4 || row > 14 ? -2.0 : min(2.92, start - 0.37 * Float(i)))
                    let duration = portal ? 1.24 : 1.05 + 0.80 * random()
                    func tier(_ a: Float, _ b: Float, _ scale: Float, _ type: Float) {
                        towers.append(
                            Block(
                                footprint: SIMD4(x, y, w * scale, d * scale),
                                levels: SIMD4(a, b, delay, duration), style: SIMD4(r, type, inset * scale, angle)))
                    }
                    if landmark {
                        tier(0, h * 0.61, 1.04, 1)
                        tier(h * 0.61, h * 0.82, 0.82, 1)
                        tier(h * 0.82, h, 0.59, 5)
                        tier(h, h + 5, 0.26, 4)
                        tier(h + 5, h + 63, 0.053, 6)
                    } else if r < 0.32 && h > 45 {
                        tier(0, h * 0.74, 1, kind)
                        tier(h * 0.74, h, 0.77, kind)
                        tier(h, h + 4, 0.49, 4)
                    } else {
                        tier(0, h, 1, kind)
                        tier(h, h + 4.4, 0.50, 4)
                        if r > 0.86 && h > 87 { tier(h + 4.4, h + 28, 0.036, 6) }
                    }
                }
            }
        }
        for y: Float in [234, 306] {
            let x = avenue(y)
            let z: Float = y < 250 ? 33 : 38
            for (lo, hi, kind): (Float, Float, Float) in [(z - 1, z, 4), (z, z + 7.5, 1)] {
                towers.append(
                    Block(
                        footprint: SIMD4(x, y, 46, 4.6), levels: SIMD4(lo, hi, 0.12, 1.24),
                        style: SIMD4(0.59, kind, 0.6, 0)))
            }
        }
        for index in -7...32 {
            let y = Float(index * 29)
            for side: Float in [-1, 1] {
                let x = avenue(y) + 18.65 * side
                towers.append(
                    Block(
                        footprint: SIMD4(x, y, 0.119, 0.119),
                        levels: SIMD4(0, 6.8, -1, 0.9), style: SIMD4(0.3, 4, 0.04, 0)))
                towers.append(
                    Block(
                        footprint: SIMD4(x - side * 0.70, y, 0.92, 0.22),
                        levels: SIMD4(6.8, 7.03, -1, 0.9), style: SIMD4(0.3, 7, 0.05, 0)))
            }
        }
        return towers
    }

    enum Failure: LocalizedError {
        case resource(String)
        var errorDescription: String? {
            switch self {
            case .resource(let name): return "Skyline could not prepare \(name)."
            }
        }
    }

    /// A transparent overlay for the printed side of the sheet. The logo is
    /// sampled separately from the supplied photograph in the fragment stage.
    static func draftingLayer() throws -> CGImage {
        let width = 2560
        let height = 1600
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let c = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.resource("the printing plate") }
        c.clear(CGRect(x: 0, y: 0, width: width, height: height))
        c.translateBy(x: 1280, y: 800)
        c.scaleBy(x: 0.8, y: 0.8)
        func pen(_ alpha: CGFloat, _ width: CGFloat = 1.8) {
            c.setStrokeColor(red: 0.55, green: 0.85, blue: 1, alpha: alpha)
            c.setLineWidth(width)
        }
        func line(_ x: CGFloat, _ y: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
            c.move(to: CGPoint(x: x, y: y))
            c.addLine(to: CGPoint(x: x2, y: y2))
            c.strokePath()
        }
        func label(
            _ name: String, x: CGFloat, y: CGFloat, size: CGFloat, tracking: CGFloat, weight: String = "Menlo-Regular",
            alpha: CGFloat = 1
        ) {
            let attrs =
                [
                    kCTFontAttributeName: CTFontCreateWithName(weight as CFString, size, nil),
                    kCTKernAttributeName: tracking,
                    kCTForegroundColorAttributeName: CGColor(red: 0.90, green: 0.96, blue: 1, alpha: alpha),
                ] as [CFString: Any]
            let string = CFAttributedStringCreate(nil, name as CFString, attrs as CFDictionary)!
            let text = CTLineCreateWithAttributedString(string)
            let bounds = CTLineGetBoundsWithOptions(text, [.useGlyphPathBounds])
            c.textPosition = CGPoint(x: x - bounds.midX, y: y - bounds.midY)
            CTLineDraw(text, c)
        }
        // Sectional elevations, deliberately broken at the edges of the plate.
        for sign: CGFloat in [-1, 1] {
            c.saveGState()
            c.scaleBy(x: sign, y: 1)
            let tops: [CGFloat] = sign > 0 ? [170, 540, 120, 290, -90] : [-15, 250, 605, 110, 315]
            for (i, top) in tops.enumerated() {
                let x = 815 + CGFloat(i) * 167
                pen(0.44)
                line(x, -489, x, top)
                line(x, top, x + 120, top)
                line(x + 120, top, x + 120, -489)
                c.stroke(CGRect(x: x + 17, y: top, width: 86, height: 38))
                if top > 290 { line(x + 60, top + 38, x + 60, top + 156) }
                pen(0.25, 1.4)
                for k in 1..<6 { line(x + CGFloat(20 * k), -489, x + CGFloat(20 * k), top) }
                for h in stride(from: top - 22, through: -489, by: -22) { line(x, h, x + 120, h) }
                line(x - 7, top + 7, x + 127, top + 7)
            }
            pen(0.57, 2)
            line(728, -489, 1595, -489)
            for j in 0...3 { line(728, -515 - CGFloat(j * 15), 1595, -515 - CGFloat(j * 15)) }
            c.restoreGState()
        }
        pen(0.50, 1.65)
        c.setLineDash(phase: 0, lengths: [27, 8, 5, 8])
        for y: CGFloat in [750, 150, -450] { line(-1580, y, 1580, y) }
        for x: CGFloat in [-600, 600] { line(x, 980, x, -918) }
        c.strokeEllipse(in: CGRect(x: -602, y: -452, width: 1204, height: 1204))
        c.setLineDash(phase: 0, lengths: [])
        pen(0.76, 2.3)
        for x: CGFloat in [-600, 600] {
            for y: CGFloat in [750, -450] {
                line(x - 47, y, x + 47, y)
                line(x, y - 47, x, y + 47)
                c.strokeEllipse(in: CGRect(x: x - 16, y: y - 16, width: 32, height: 32))
            }
            for y: CGFloat in [150, -450, 750] {
                let dx: CGFloat = x.sign == .minus ? -110 : 110
                line(x + dx - 14, y - 14, x + dx + 14, y + 14)
                line(x + dx - 34, y, x + dx + 34, y)
            }
            line(x - 14, 852, x + 14, 880)
        }
        for x: CGFloat in [-710, 710] { line(x, -496, x, 783) }
        line(-644, 866, -86, 866)
        line(86, 866, 644, 866)
        label("1 200", x: 0, y: 866, size: 30, tracking: 3.5, alpha: 0.8)
        label("ProCAD", x: 0, y: -628, size: 221, tracking: -6, weight: "HelveticaNeue-Bold")
        label("INTERIORS   /   EXTERIORS   /   LANDSCAPE", x: 0, y: -812, size: 30, tracking: 4, alpha: 0.96)
        c.setStrokeColor(red: 0.68, green: 1, blue: 0.10, alpha: 0.98)
        c.setLineWidth(6)
        line(-586, -812, -490, -812)
        line(490, -812, 586, -812)
        guard let image = c.makeImage() else { throw Failure.resource("the title") }
        return image
    }
}
