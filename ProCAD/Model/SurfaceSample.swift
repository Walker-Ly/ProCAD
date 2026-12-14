import CoreGraphics
import Foundation
import ImageIO

/// Self-contained, bounded albedo image. Re-encoding discards the source
/// URL, metadata, embedded thumbnails and location information.
struct SurfaceSample: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let data: Data

    static func make(_ bytes: Data, name: String) throws -> Self {
        try check(bytes.count <= 32 * 1024 * 1024, "Material image exceeds 32 MB.")
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1024,
        ]
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
            let context = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw CADFailure("Cannot read that finish sample.") }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(rect)
        context.draw(image, in: rect)
        let output = NSMutableData()
        guard let flat = context.makeImage(),
            let encoder = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil)
        else { throw CADFailure("Cannot create surface image.") }
        CGImageDestinationAddImage(encoder, flat, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        try check(CGImageDestinationFinalize(encoder), "Material image conversion failed.")
        let result = Self(id: UUID(), name: String(name.prefix(80)), data: output as Data)
        try result.validate()
        return result
    }
    func validate() throws {
        guard (1...80).contains(name.count), data.count <= 3 * 1024 * 1024,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            CGImageSourceGetType(source) as String? == "public.jpeg",
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let w = properties[kCGImagePropertyPixelWidth] as? Int,
            let h = properties[kCGImagePropertyPixelHeight] as? Int,
            (4...1024).contains(w), (4...1024).contains(h),
            CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
                != nil
        else { throw CADFailure("Missing, corrupt or oversized surface image.") }
    }
    func finish(repeatMM: Double = 1200, angle: Double = 0) -> Finish {
        var value = Finish(name, 0xFFFFFF, 0.035, 0.4)
        value.sampleID = id
        value.repeatMM = repeatMM
        value.grainAngle = angle
        return value
    }
}
