import CoreGraphics
import Foundation

/// Tracing. Registration is stored in the same XY frame as the accepted
/// centerlines. No source file path, PDF actions or external links survive.
struct Tracing: Codable, Equatable, Sendable {
    struct Segment: Codable, Equatable, Sendable {
        let a, b: Point2
    }
    var level: PartID
    let name: String
    let page: Int
    let lower, upper: Point2
    let segments: [Segment]
    let width, height: Int
    let grayscale: Data
    var opacity = 0.38

    func validate() throws {
        func finite(_ p: Point2) -> Bool { abs(p.x) <= 1e9 && abs(p.y) <= 1e9 }
        try check(
            finite(lower) && finite(upper) && lower.x <= upper.x && lower.y <= upper.y && page >= 1 && name.count <= 128
                && (0.05...1).contains(opacity),
            "Invalid plan registration.")
        if grayscale.isEmpty {
            try check(
                width == 0 && height == 0 && (1...16384).contains(segments.count)
                    && segments.allSatisfy { finite($0.a) && finite($0.b) }, "Invalid drawing reference.")
        } else {
            try check(
                (8...2048).contains(width) && (8...2048).contains(height) && grayscale.count == width * height
                    && segments.isEmpty && upper.x > lower.x && upper.y > lower.y,
                "Invalid reference sheet image.")
        }
    }
    func image(inverted: Bool) -> CGImage? {
        guard !grayscale.isEmpty, let provider = CGDataProvider(data: grayscale as CFData) else { return nil }
        let table: [CGFloat] = inverted ? [1, 0] : [0, 1]
        return table.withUnsafeBufferPointer { values in
            CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: provider, decode: values.baseAddress,
                shouldInterpolate: true, intent: .defaultIntent)
        }
    }
}
