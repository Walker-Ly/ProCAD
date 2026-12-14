import CoreGraphics
import Foundation
@preconcurrency import MetalKit
import simd

private struct CaptureUniforms {
    var frame: FrameUniforms
    var index: UInt32
    var bounces: UInt32
    var epsilon: Float
    var rowOffset: UInt32 = 0
    var glass: UInt32 = 0
}

private struct TraceGeometry {
    let key: [UInt64]
    let origin: Point3
    let bounds: Extents
    let vertices, indices: MTLBuffer
    let structure: MTLAccelerationStructure

    init(_ input: RenderInput, key: [UInt64], gpu: MTLDevice, queue: MTLCommandQueue) throws {
        self.key = key
        let extents = Extents(scene: input.scene, project: input.project)
        bounds = extents
        origin = extents.center
        var vertexCount = 0
        var indexCount = 0
        let compact =
            input.project.features.lazy.filter { $0.visible && $0.component?.category.plant == true }.count > 32
        for f in input.project.features where f.visible {
            guard let b = input.scene.body(f.id) else { throw CADFailure("Missing visible geometry.") }
            let plant = Arbor.mesh(for: f, compact: compact)
            vertexCount += plant?.vertices.count ?? Int(b.fine.vertexCount)
            indexCount += plant?.indices.count ?? Int(b.fine.indexCount)
        }
        try check(vertexCount > 0 && indexCount > 0, "Show a body to render a photograph.")
        try check(
            vertexCount <= 3_000_000 && indexCount <= 6_000_000,
            "This render exceeds the two-million triangle limit. Isolate fewer bodies.")
        let stride = MemoryLayout<PCVertex>.stride
        guard let vb = gpu.makeBuffer(length: vertexCount * stride, options: .storageModeShared),
            let ib = gpu.makeBuffer(length: indexCount * 4, options: .storageModeShared)
        else {
            throw CADFailure("Unable to allocate the ray-tracing mesh.")
        }
        vertices = vb
        indices = ib
        let v = vb.contents().bindMemory(to: PCVertex.self, capacity: vertexCount)
        let idx = ib.contents().bindMemory(to: UInt32.self, capacity: indexCount)
        // One shared, camera-independent acceleration structure per visible
        // generation list. Use body indices here in place of picking IDs.
        var offset = 0
        var ni = 0
        var part = UInt32(0)
        for feature in input.project.features where feature.visible {
            try Task.checkCancellation()
            guard let b = input.scene.body(feature.id), let src = b.fine.vertices, let ids = b.fine.indices else {
                throw CADFailure("Missing mesh data.")
            }
            let delta = b.origin.value - origin
            if let plant = Arbor.mesh(for: feature, compact: compact) {
                plant.positioned(feature, offset: delta, body: part, into: v + offset)
                for (j, k) in plant.indices.enumerated() { idx[ni + j] = UInt32(offset) + k }
                ni += plant.indices.count
                offset += plant.vertices.count
                part += 1
                continue
            }
            for j in 0..<Int(b.fine.vertexCount) {
                var p = src[j]
                let xyz = p.position
                p.position = (
                    Float(delta.x + Double(xyz.0)), Float(delta.y + Double(xyz.1)), Float(delta.z + Double(xyz.2))
                )
                p.face = part
                v[offset + j] = p
            }
            for j in 0..<Int(b.fine.indexCount) {
                idx[ni + j] = UInt32(offset) + ids[j]
            }
            ni += Int(b.fine.indexCount)
            offset += Int(b.fine.vertexCount)
            part += 1
        }
        // A scene-wide float representation may collapse small details far
        // from the pivot even if each local mesh was individually valid.
        for i in Swift.stride(from: 0, to: indexCount, by: 3) {
            if i.isMultiple(of: 12288) { try Task.checkCancellation() }
            let a = v[Int(idx[i])]
            let b = v[Int(idx[i + 1])]
            let c = v[Int(idx[i + 2])]
            func p(_ v: PCVertex) -> F3 { F3(v.position.0, v.position.1, v.position.2) }
            func n(_ v: PCVertex) -> F3 { F3(v.normal.0, v.normal.1, v.normal.2) }
            let cross = simd_cross(p(b) - p(a), p(c) - p(a))
            guard simd_length_squared(cross) > 0,
                (a.face & 0xc000_0000) != 0 || dot(cross, n(a) + n(b) + n(c)) > 0
            else {
                throw CADFailure(
                    "A surface loses precision in the ray-tracing frame. Isolate nearer bodies or reduce the model's coordinate range."
                )
            }
        }
        try Task.checkCancellation()
        let geometry = MTLAccelerationStructureTriangleGeometryDescriptor()
        geometry.vertexBuffer = vb
        geometry.vertexFormat = .float3
        geometry.vertexStride = stride
        geometry.indexBuffer = ib
        geometry.indexType = .uint32
        geometry.triangleCount = indexCount / 3
        geometry.opaque = true
        let description = MTLPrimitiveAccelerationStructureDescriptor()
        description.geometryDescriptors = [geometry]
        let sizes = gpu.accelerationStructureSizes(descriptor: description)
        guard let accel = gpu.makeAccelerationStructure(size: sizes.accelerationStructureSize),
            let scratch = gpu.makeBuffer(length: max(1, sizes.buildScratchBufferSize), options: .storageModePrivate),
            let command = queue.makeCommandBuffer(), let encoder = command.makeAccelerationStructureCommandEncoder()
        else {
            throw CADFailure("Insufficient memory to build the ray accelerator.")
        }
        encoder.build(
            accelerationStructure: accel, descriptor: description, scratchBuffer: scratch, scratchBufferOffset: 0)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        structure = accel
    }
}

private struct Film {
    let accumulation, geometry, albedo, tempA, tempB, pixels: MTLTexture
    var width: Int { pixels.width }
    var height: Int { pixels.height }
    init(width: Int, height: Int, gpu: MTLDevice) throws {
        try check(
            (1...4096).contains(width) && (1...4096).contains(height) && width * height <= 9_000_000,
            "The photographic render limit is 9 megapixels.")
        func allocate(_ format: MTLPixelFormat, shared: Bool = false) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = shared ? .shared : .private
            guard let t = gpu.makeTexture(descriptor: d) else {
                throw CADFailure("Insufficient memory for photographic rendering.")
            }
            return t
        }
        accumulation = try allocate(.rgba32Float)
        geometry = try allocate(.rgba32Float)
        albedo = try allocate(.rgba16Float)
        tempA = try allocate(.rgba16Float)
        tempB = try allocate(.rgba16Float)
        pixels = try allocate(.rgba8Unorm, shared: true)
    }
    func image() throws -> CGImage {
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { buffer in
            pixels.getBytes(
                buffer.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        guard let provider = CGDataProvider(data: data as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw CADFailure("Cannot resolve the rendered pixels.") }
        return image
    }
}

/// A serial photographic renderer. The caller can cancel after any sample.
/// No shader compilation, acceleration build or GPU wait runs on the main actor.
private final class Integrator {
    let vision: VisionDevice
    let integrate, develop, expose: MTLComputePipelineState
    let queue: MTLCommandQueue
    private var geometry: TraceGeometry?
    private var film: Film?
    private var custom: [UUID: (Data, MTLTexture)] = [:]

    init(device: VisionDevice) throws {
        let gpu = device.gpu
        try check(
            gpu.supportsRaytracing, "This device does not support Metal ray tracing. Use Studio for rasterized views.")
        guard let queue = gpu.makeCommandQueue(maxCommandBufferCount: 2) else {
            throw CADFailure("Cannot create a photographic render queue.")
        }
        self.queue = queue
        vision = device
        let code = try String(
            contentsOf: device.shaderFolder.appendingPathComponent("Radiance.metal.txt"), encoding: .utf8)
        let library = try gpu.makeLibrary(source: device.commonSource + "\n" + code, options: nil)
        func stage(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else {
                throw CADFailure("Missing Radiance kernel \(name).")
            }
            return try gpu.makeComputePipelineState(function: function)
        }
        integrate = try stage("integrate")
        develop = try stage("develop")
        expose = try stage("expose")
    }
    private func dispatch(
        _ encoder: MTLComputeCommandEncoder, _ pipeline: MTLComputePipelineState, _ film: Film, rows: Int? = nil
    ) {
        let w = min(16, pipeline.threadExecutionWidth)
        let h = min(8, pipeline.maxTotalThreadsPerThreadgroup / w)
        encoder.dispatchThreads(
            MTLSize(width: film.width, height: rows ?? film.height, depth: 1),
            threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1))
        encoder.endEncoding()
    }
    private func encode(
        _ capture: inout CaptureUniforms, film: Film, scene: TraceGeometry, parts: MTLBuffer,
        textures: [MTLTexture], lamps: [PanelLamp], rows: Int, command: MTLCommandBuffer
    ) throws {
        guard let e = command.makeComputeCommandEncoder() else { throw CADFailure("Cannot trace this sample.") }
        e.label = "Radiance · light transport"
        e.setComputePipelineState(integrate)
        e.setBytes(&capture, length: MemoryLayout<CaptureUniforms>.stride, index: 0)
        e.setAccelerationStructure(scene.structure, bufferIndex: 1)
        e.setBuffer(scene.vertices, offset: 0, index: 2)
        e.setBuffer(scene.indices, offset: 0, index: 3)
        e.setBuffer(parts, offset: 0, index: 4)
        lamps.withUnsafeBytes { data in e.setBytes(data.baseAddress!, length: data.count, index: 5) }
        e.setTexture(film.accumulation, index: 0)
        e.setTexture(film.geometry, index: 1)
        e.setTexture(film.albedo, index: 2)
        e.setTexture(vision.atlas, index: 3)
        e.setTexture(vision.garden, index: 4)
        for i in 0..<16 { e.setTexture(i < textures.count ? textures[i] : vision.atlas, index: 5 + i) }
        e.setTexture(vision.grounds, index: 21)
        dispatch(e, integrate, film, rows: rows)
    }
    private func resolve(_ capture: inout CaptureUniforms, film: Film, command: MTLCommandBuffer) throws {
        var input = film.accumulation
        for (i, scale) in [1, 2, 4].enumerated() {
            guard let e = command.makeComputeCommandEncoder() else { throw CADFailure("Cannot filter the photograph.") }
            e.label = "Radiance · denoise"
            e.setComputePipelineState(develop)
            e.setBytes(&capture, length: MemoryLayout<CaptureUniforms>.stride, index: 0)
            var step = UInt32(scale)
            e.setBytes(&step, length: 4, index: 1)
            let output = i.isMultiple(of: 2) ? film.tempA : film.tempB
            e.setTexture(input, index: 0)
            e.setTexture(film.geometry, index: 1)
            e.setTexture(film.albedo, index: 2)
            e.setTexture(output, index: 3)
            dispatch(e, develop, film)
            input = output
        }
        guard let e = command.makeComputeCommandEncoder() else { throw CADFailure("Cannot tone map photograph.") }
        e.setComputePipelineState(expose)
        e.setBytes(&capture, length: MemoryLayout<CaptureUniforms>.stride, index: 0)
        e.setTexture(input, index: 0)
        e.setTexture(film.pixels, index: 1)
        dispatch(e, expose, film)
    }
    func render(_ input: RenderInput, width: Int, height: Int, samples: Int, report: PhotoProgress?) throws -> CGImage {
        try Task.checkCancellation()
        try check((1...512).contains(samples), "Choose 1–512 samples.")
        try check(
            input.settings.section == nil && input.settings.style != .wire,
            "Close the section and wireframe before ray tracing.")
        let gpu = vision.gpu
        let key = input.project.features.compactMap { $0.visible ? input.scene.body($0.id)?.generation : nil }
        if geometry?.key != key {
            geometry = nil
            geometry = try TraceGeometry(input, key: key, gpu: gpu, queue: queue)
        }
        try Task.checkCancellation()
        defer {
            if let film = self.film, film.width * film.height > 2_000_000 { self.film = nil }
        }
        if film?.width != width || film?.height != height {
            film = nil
            try Task.checkCancellation()
            film = try Film(width: width, height: height, gpu: gpu)
        }
        guard let scene = geometry, let film else { throw CADFailure("Photographic pipeline is unavailable.") }
        var textures = [MTLTexture]()
        let samplesByID = Dictionary(uniqueKeysWithValues: (input.project.samples ?? []).map { ($0.id, $0.data) })
        custom = custom.filter { samplesByID[$0.key] != nil }
        var slots = [UUID: Int]()
        var parts = [PartUniforms]()
        for feature in input.project.features where feature.visible {
            guard let body = input.scene.body(feature.id) else { throw CADFailure("Inconsistent scene.") }
            var slot = 0
            if let id = feature.finish.sampleID {
                if let index = slots[id] {
                    slot = index
                } else {
                    guard let data = samplesByID[id], textures.count < 16 else {
                        throw CADFailure("Missing custom texture.")
                    }
                    if custom[id]?.0 != data {
                        let t = try MTKTextureLoader(device: gpu).newTexture(
                            data: data,
                            options: [.SRGB: true, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft])
                        custom[id] = (data, t)
                    }
                    guard let texture = custom[id]?.1 else { throw CADFailure("Cannot load surface map.") }
                    slot = textures.count
                    slots[id] = slot
                    textures.append(texture)
                }
            }
            parts.append(PartUniforms.make(feature, body: body, camera: input.settings.camera, textureIndex: slot))
        }
        guard
            let uniforms = parts.withUnsafeBytes({ bytes in
                gpu.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            })
        else { throw CADFailure("Cannot allocate finish data.") }
        var frame = FrameUniforms.make(
            settings: input.settings, bounds: scene.bounds, size: CGSize(width: width, height: height),
            shadows: input.settings.shadows, contact: false)
        frame.grounds = input.lawnContext
        let lamps = PanelLamp.all(for: input)
        frame.axes.z = Float(lamps.count)
        let panelData = lamps.isEmpty ? [PanelLamp.dummy] : lamps
        var capture = CaptureUniforms(
            frame: frame, index: 0, bounces: 4, epsilon: max(0.00001, Float(scene.bounds.radius) * 0.0000016))
        capture.glass = parts.contains(where: { $0.texture.x == 23 }) ? 1 : 0
        var nextPreview = 3
        for i in 0..<samples {
            try Task.checkCancellation()
            let final = i == samples - 1
            let preview = i + 1 == nextPreview && !final && report != nil
            if preview { nextPreview *= 3 }
            // Limit each submission on the base M1. Long exports yield
            // between strips and can be canceled even within one sample.
            let tileRows = min(height, max(16, (655360 / width) / 8 * 8))
            for y in stride(from: 0, to: height, by: tileRows) {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let command = queue.makeCommandBuffer() else {
                        throw CADFailure("Cannot start the next sample.")
                    }
                    capture.index = UInt32(i)
                    capture.rowOffset = UInt32(y)
                    let rows = min(tileRows, height - y)
                    try encode(
                        &capture, film: film, scene: scene, parts: uniforms, textures: textures, lamps: panelData,
                        rows: rows, command: command)
                    if y + rows == height && (final || preview) {
                        capture.rowOffset = 0
                        try resolve(&capture, film: film, command: command)
                    }
                    command.commit()
                    command.waitUntilCompleted()
                    if let error = command.error { throw error }
                }
            }
            try Task.checkCancellation()
            if let report { report(i + 1, preview ? try film.image() : nil) }
        }
        return try film.image()
    }
}
typealias PhotoProgress = @Sendable (Int, CGImage?) -> Void

actor Radiance {
    private var integrator: Integrator?
    func photo(
        _ input: RenderInput, device: VisionDevice, width: Int, height: Int, samples: Int,
        report: PhotoProgress? = nil
    ) throws -> CGImage {
        try Task.checkCancellation()
        if integrator?.vision !== device { integrator = try Integrator(device: device) }
        guard let integrator else { throw CADFailure("Photographic rendering is unavailable.") }
        return try integrator.render(input, width: width, height: height, samples: samples, report: report)
    }
    func purge() { integrator = nil }
}
