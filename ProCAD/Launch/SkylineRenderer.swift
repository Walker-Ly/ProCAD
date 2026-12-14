import Foundation
@preconcurrency import MetalKit

/// The loader returns only immutable resources. The window and offline
/// exporter each create their own queue and own their scratch textures.
final class SkylineResources: @unchecked Sendable {
    static let output: MTLPixelFormat = .bgra8Unorm_srgb
    let gpu: MTLDevice
    let city: MTLBuffer
    let count: Int
    let plate, photograph: MTLTexture
    let sky, glass, lens, paper: MTLRenderPipelineState
    let overlay, solid: MTLDepthStencilState

    init(source: URL? = nil, logo: URL? = nil) throws {
        guard let gpu = MTLCreateSystemDefaultDevice(),
            let source = source ?? Bundle.main.url(forResource: "Skyline.metal", withExtension: "txt"),
            let logo = logo ?? Bundle.main.url(forResource: "Skyline", withExtension: "png")
        else { throw Skyline.Failure.resource("Metal or the launch resources") }
        self.gpu = gpu
        let library = try gpu.makeLibrary(source: String(contentsOf: source, encoding: .utf8), options: nil)
        func state(_ vertex: String, _ fragment: String, _ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            try Task.checkCancellation()
            let spec = MTLRenderPipelineDescriptor()
            spec.label = "Skyline · " + fragment
            spec.vertexFunction = library.makeFunction(name: vertex)
            spec.fragmentFunction = library.makeFunction(name: fragment)
            spec.depthAttachmentPixelFormat = .depth32Float
            spec.colorAttachments[0].pixelFormat = format
            return try gpu.makeRenderPipelineState(descriptor: spec)
        }
        func depth(_ enabled: Bool) throws -> MTLDepthStencilState {
            let spec = MTLDepthStencilDescriptor()
            spec.isDepthWriteEnabled = enabled
            spec.depthCompareFunction = enabled ? .less : .always
            guard let result = gpu.makeDepthStencilState(descriptor: spec) else {
                throw Skyline.Failure.resource("the depth buffer")
            }
            return result
        }
        sky = try state("fullscreen", "skylineBackdrop", .rgba16Float)
        glass = try state("raiseTower", "towerGlass", .rgba16Float)
        lens = try state("fullscreen", "flightFinish", Self.output)
        paper = try state("paperRoll", "blueprint", Self.output)
        solid = try depth(true)
        overlay = try depth(false)
        try Task.checkCancellation()
        let loader = MTKTextureLoader(device: gpu)
        let options: [MTKTextureLoader.Option: Any] = [
            .SRGB: true, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft,
            .textureUsage: NSNumber(value: MTLTextureUsage.shaderRead.rawValue),
        ]
        photograph = try loader.newTexture(URL: logo, options: options)
        plate = try loader.newTexture(cgImage: Skyline.draftingLayer(), options: options)
        try Task.checkCancellation()
        let blocks = Skyline.city()
        guard MemoryLayout<Skyline.Block>.stride == 48, MemoryLayout<Skyline.Flight>.stride == 96,
            let city = blocks.withUnsafeBytes({ bytes in
                gpu.makeBuffer(bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            })
        else { throw Skyline.Failure.resource("the skyline geometry") }
        self.city = city
        count = blocks.count
    }
}

/// One sequential producer per instance. Scratch textures are reused in
/// command-queue order. Only the movie exporter waits for GPU completion.
final class SkylineRenderer {
    let resources: SkylineResources
    private let queue: MTLCommandQueue
    private var depth, hdr: MTLTexture?

    init(_ resources: SkylineResources) throws {
        self.resources = resources
        guard let queue = resources.gpu.makeCommandQueue(maxCommandBufferCount: 3) else {
            throw Skyline.Failure.resource("a command queue")
        }
        self.queue = queue
    }

    private func attachment(_ size: MTLTexture, format: MTLPixelFormat) throws -> MTLTexture {
        let spec = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format, width: size.width,
            height: size.height, mipmapped: false)
        let depth = format == .depth32Float
        spec.usage = depth ? .renderTarget : [.shaderRead, .renderTarget]
        spec.storageMode = depth && resources.gpu.supportsFamily(.apple4) ? .memoryless : .private
        guard let image = resources.gpu.makeTexture(descriptor: spec) else {
            throw Skyline.Failure.resource("a frame attachment")
        }
        return image
    }

    func encode(to drawable: MTLTexture, time: Double) throws -> MTLCommandBuffer {
        let r = resources
        guard drawable.pixelFormat == SkylineResources.output,
            let command = queue.makeCommandBuffer()
        else { throw Skyline.Failure.resource("a video frame") }
        command.label = "Skyline flight"
        if depth?.width != drawable.width || depth?.height != drawable.height {
            depth = try attachment(drawable, format: .depth32Float)
            hdr = try attachment(drawable, format: .rgba16Float)
        }
        guard let depth, let hdr else { throw Skyline.Failure.resource("a render target") }
        var flight = Skyline.camera(time: time, width: drawable.width, height: drawable.height)
        func pass(_ texture: MTLTexture) throws -> MTLRenderCommandEncoder {
            let spec = MTLRenderPassDescriptor()
            spec.colorAttachments[0].texture = texture
            spec.colorAttachments[0].loadAction = .clear
            spec.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 1)
            spec.colorAttachments[0].storeAction = .store
            spec.depthAttachment.texture = depth
            spec.depthAttachment.loadAction = .clear
            spec.depthAttachment.clearDepth = 1
            spec.depthAttachment.storeAction = .dontCare
            guard let e = command.makeRenderCommandEncoder(descriptor: spec) else {
                throw Skyline.Failure.resource("a render pass")
            }
            let size = MemoryLayout<Skyline.Flight>.stride
            e.setVertexBytes(&flight, length: size, index: 1)
            e.setFragmentBytes(&flight, length: size, index: 1)
            return e
        }
        let covered = flight.reveal.x >= 1
        if !covered {
            let city = try pass(hdr)
            city.setRenderPipelineState(r.sky)
            city.setDepthStencilState(r.overlay)
            city.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            city.setRenderPipelineState(r.glass)
            city.setDepthStencilState(r.solid)
            city.setFrontFacing(.counterClockwise)
            city.setCullMode(.back)
            city.setVertexBuffer(r.city, offset: 0, index: 0)
            city.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 96, instanceCount: r.count)
            city.endEncoding()
        }
        let output = try pass(drawable)
        if !covered {
            output.setRenderPipelineState(r.lens)
            output.setDepthStencilState(r.overlay)
            output.setFragmentTexture(hdr, index: 0)
            output.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
        if flight.reveal.x > -0.19 {
            output.setRenderPipelineState(r.paper)
            output.setDepthStencilState(r.solid)
            output.setCullMode(.none)
            output.setFragmentTexture(r.plate, index: 0)
            output.setFragmentTexture(r.photograph, index: 1)
            output.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 1026)
        }
        output.endEncoding()
        return command
    }
}
