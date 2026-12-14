import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import MetalKit
import UniformTypeIdentifiers

@main
struct LaunchTests {
    enum Failure: Error { case issue(String) }
    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure.issue(message) }
    }
    static func verifyFlight() throws {
        let city = Skyline.city()
        try check(!city.isEmpty && city.count < 6000, "Invalid instance count")
        var last: Float = 0
        for i in 0...740 {
            let t = Double(i) / 100
            let f = Skyline.camera(time: t, width: 1480, height: 900)
            let p = SIMD3(f.eye.x, f.eye.y, f.eye.z)
            let up = SIMD3(f.up.x, f.up.y, f.up.z)
            let forward = SIMD3(f.forward.x, f.forward.y, f.forward.z)
            let right = SIMD3(f.right.x, f.right.y, f.right.z)
            try check(p.z >= 9.9 && f.up.w > 1 && f.right.w > 0.01, "Invalid eye or field of view")
            try check(
                abs(length(forward) - 1) < 0.00002 && length(cross(right, forward) - up) < 0.00002,
                "Camera lost its basis")
            try check(i == 0 || last <= f.reveal.x, "Sheet reversal")
            last = f.reveal.x
            if i % 2 != 0 || f.reveal.x > 1 { continue }
            for b in city where abs(p.y - b.footprint.y) < 60 && abs(p.x - b.footprint.x) < 60 {
                let a = b.style.w
                let delta = SIMD2(p.x - b.footprint.x, p.y - b.footprint.y)
                let x = dot(delta, SIMD2(cos(a), sin(a)))
                let y = dot(delta, SIMD2(-sin(a), cos(a)))
                let s = min(1, max(0, (Float(t) - b.levels.z) / b.levels.w))
                let rise = s * s * (3 - 2 * s)
                let hit =
                    abs(x) <= b.footprint.z + 1 && abs(y) <= b.footprint.w + 1 && p.z >= b.levels.x * rise - 1
                    && p.z <= b.levels.y * rise + 1
                try check(!hit, "Camera intersects a tower at \(t)s")
            }
        }
        try check(last > 1.07, "Blueprint failed to unroll")
    }

    static func texture(_ gpu: MTLDevice, _ width: Int, _ height: Int) throws -> MTLTexture {
        let spec = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: SkylineResources.output,
            width: width, height: height, mipmapped: false)
        spec.usage = .renderTarget
        spec.storageMode = .shared
        guard let image = gpu.makeTexture(descriptor: spec) else { throw Failure.issue("Target allocation failed") }
        return image
    }
    @discardableResult
    static func render(_ renderer: SkylineRenderer, _ image: MTLTexture, _ t: Double) throws -> Double {
        let command = try renderer.encode(to: image, time: t)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        try check(command.status == .completed, "Could not draw frame")
        return 1000 * (command.gpuEndTime - command.gpuStartTime)
    }

    static func snapshot(_ image: MTLTexture, _ name: String) throws -> UInt64 {
        let (w, h) = (image.width, image.height)
        var data = Data(count: w * h * 4)
        data.withUnsafeMutableBytes { p in
            image.getBytes(p.baseAddress!, bytesPerRow: 4 * w, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        }
        var bright = 0
        var dark = 0
        var signature: UInt64 = 0
        for offset in stride(from: 0, to: data.count, by: 124) {
            let y = data[offset + 1]
            if y > 160 { bright += 1 }
            if y < 110 { dark += 1 }
            signature = signature &* 31 &+ UInt64(y)
        }
        try check(bright > 30 && dark > 100, "Flat output in \(name)")
        let flags = CGBitmapInfo(
            rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
        guard
            let bitmap = CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: flags,
                provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: true,
                intent: .defaultIntent),
            let dest = CGImageDestinationCreateWithURL(
                URL(fileURLWithPath: ".build/\(name).png") as CFURL,
                UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.issue("Failed to create a PNG") }
        CGImageDestinationAddImage(dest, bitmap, nil)
        try check(CGImageDestinationFinalize(dest), "PNG encoding error")
        return signature
    }

    static func movie(_ renderer: SkylineRenderer) throws {
        let url = URL(fileURLWithPath: ".build/Skyline.mp4")
        let width = 1600
        let height = 1000
        let fps: Int32 = 60
        let frames = Int((Double(fps) * Skyline.duration).rounded())
        try Reel.encode(
            to: url, device: renderer.resources.gpu, width: width, height: height, frames: frames, fps: fps,
            rate: 19_000_000,
            draw: { i, texture in
                try render(renderer, texture, Double(i) / Double(fps))
            })
        print("Skyline H264 preview, \(width)×\(height), \(frames) frames at \(fps)fps")
    }

    static func main() async throws {
        try verifyFlight()
        let start = Date()
        let resources = try SkylineResources(
            source: URL(fileURLWithPath: "ProCAD/Launch/Skyline.metal.txt"),
            logo: URL(fileURLWithPath: "ProCAD/ProVision/Skyline.png"))
        let renderer = try SkylineRenderer(resources)
        print("Skyline \(resources.count) instances • \(Int(-start.timeIntervalSinceNow * 1000)) ms setup")
        let target = try texture(resources.gpu, 1440, 900)
        var frames = Set<UInt64>()
        for tick in [4, 11, 17, 24, 29, 34, 41, 47, 51, 54, 57, 60, 68] {
            let ms = try render(renderer, target, Double(tick) / 10)
            let signature = try snapshot(target, "launch-\(tick)")
            try check(frames.insert(signature).inserted, "Repeated animation frame \(tick)")
            print(String(format: "%.1fs · GPU %.2f ms", Double(tick) / 10, ms))
        }
        if CommandLine.arguments.contains("--movie") {
            try movie(renderer)
            let asset = AVURLAsset(url: URL(fileURLWithPath: ".build/Skyline.mp4"))
            let duration = try await asset.load(.duration)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            try check(
                abs(duration.seconds - Skyline.duration) < 0.02 && tracks.count == 1,
                "Movie duration or video track mismatch")
            let decoder = AVAssetImageGenerator(asset: asset)
            decoder.requestedTimeToleranceBefore = .zero
            decoder.requestedTimeToleranceAfter = .zero
            for seconds in [0.45, 3.15, 5.4, 6.9] {
                let decoded = try await decoder.image(at: CMTime(seconds: seconds, preferredTimescale: 600))
                try check(decoded.image.width == 1600 && decoded.image.height == 1000, "Unexpected video dimensions")
            }
        }
        print("Skyline Metal validation passed")
    }
}
