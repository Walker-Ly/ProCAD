import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
@preconcurrency import Metal

/// One producer, always off the UI actor. Render into IOSurface-backed
/// encoder frames. Only the optional caption pass locks a buffer on the CPU.
/// No frame queue is allowed to grow while the encoder is backpressured.
enum Reel {
    struct Failure: LocalizedError {
        let message: String
        init(_ text: String) { message = text }
        var errorDescription: String? { message }
    }
    static func encode(
        to url: URL, device: MTLDevice, width: Int, height: Int, frames: Int, fps: Int32, rate: Int,
        draw: (Int, MTLTexture) throws -> Void, caption: ((Int, CGContext) -> Void)? = nil,
        report: ((Double) -> Void)? = nil
    ) throws {
        guard
            width >= 320 && width <= 3840 && height >= 200 && height <= 2160 && width.isMultiple(of: 2)
                && height.isMultiple(of: 2) && (1...60).contains(fps) && (1...28800).contains(frames)
        else {
            throw Failure("Invalid movie resolution or duration.")
        }
        try Task.checkCancellation()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ProCAD-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try AVAssetWriter(outputURL: file, fileType: .mp4)
        var finished = false
        defer { if !finished && writer.status == .writing { writer.cancelWriting() } }
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [
                    AVVideoAverageBitRateKey: rate, AVVideoMaxKeyFrameIntervalKey: Int(fps),
                    AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                ],
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                ],
            ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            ])
        guard writer.canAdd(input) else { throw Failure("H.264 export is unavailable.") }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? Failure("Could not start the movie.") }
        writer.startSession(atSourceTime: .zero)
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache,
            let pool = adaptor.pixelBufferPool
        else { throw Failure("Unable to share frames with the media encoder.") }
        for i in 0..<frames {
            try Task.checkCancellation()
            try autoreleasepool {
                let deadline = Date().addingTimeInterval(15)
                while !input.isReadyForMoreMediaData {
                    try Task.checkCancellation()
                    guard writer.status == .writing, Date() < deadline else {
                        throw writer.error ?? Failure("The movie encoder stalled.")
                    }
                    Thread.sleep(forTimeInterval: 0.001)
                }
                var optional: CVPixelBuffer?
                guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &optional) == kCVReturnSuccess,
                    let buffer = optional
                else {
                    throw Failure("Unable to allocate an encoding frame.")
                }
                var frame: CVMetalTexture?
                let flags = [kCVMetalTextureUsage: MTLTextureUsage.renderTarget.rawValue] as CFDictionary
                let status = CVMetalTextureCacheCreateTextureFromImage(
                    nil, cache, buffer, flags, .bgra8Unorm_srgb, width, height, 0, &frame)
                guard status == kCVReturnSuccess, let frame, let texture = CVMetalTextureGetTexture(frame) else {
                    throw Failure("Cannot create a shared Metal video surface (\(status)).")
                }
                try withExtendedLifetime(frame) { try draw(i, texture) }
                if let caption {
                    guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else {
                        throw Failure("Cannot lock a video frame.")
                    }
                    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
                    let bits = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
                    guard let base = CVPixelBufferGetBaseAddress(buffer),
                        let g = CGContext(
                            data: base, width: width, height: height,
                            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: bits)
                    else { throw Failure("The caption surface is unavailable.") }
                    caption(i, g)
                    g.flush()
                }
                guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: fps)) else {
                    throw writer.error ?? Failure("The encoder rejected a frame.")
                }
                if i.isMultiple(of: 4) { report?(Double(i + 1) / Double(frames)) }
            }
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: fps))
        let wait = DispatchSemaphore(value: 0)
        writer.finishWriting { wait.signal() }
        guard wait.wait(timeout: .now() + 30) == .success, writer.status == .completed else {
            throw writer.error ?? Failure("Could not finalize the movie.")
        }
        finished = true
        CVMetalTextureCacheFlush(cache, 0)
        try Task.checkCancellation()
        // The destination stays untouched until a complete stream exists.
        let saved = try Data(contentsOf: file, options: .mappedIfSafe)
        try saved.write(to: url, options: .atomic)
        report?(1)
    }
}
