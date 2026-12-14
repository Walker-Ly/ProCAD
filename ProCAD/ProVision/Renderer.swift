import CoreGraphics
import Foundation
import ImageIO
@preconcurrency import MetalKit
import simd

typealias F4 = SIMD4<Float>
typealias F3 = SIMD3<Float>
struct FrameUniforms {
    var right, up, eye, clip, floor, options, light, center, axes, sun, sky, room, footprint, grounds: F4
}
struct PartUniforms {
    var offset, color, finish, marker, texture, grain, extent, lamp: F4
}

/// Pipeline states are immutable. Live view and export each own a command
/// queue, shadow attachment and resource cache, sharing only this context.
final class VisionDevice: @unchecked Sendable {
    let gpu: MTLDevice
    let samples: Int
    let atlas: MTLTexture
    let garden: MTLTexture
    let grounds: MTLTexture
    let shaderFolder: URL
    let commonSource: String
    let background, surface, glazing, line, point, shadow, ambient, winding, cap: MTLRenderPipelineState
    let test, glassDepth, overlay, accumulate, nonzero: MTLDepthStencilState
    static let depthFormat: MTLPixelFormat = .depth32Float_stencil8
    static let format: MTLPixelFormat = .bgra8Unorm_srgb
    init(source: URL? = nil) throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { throw CADFailure("ProVision requires a Metal device.") }
        guard let url = source ?? Bundle.main.url(forResource: "ProVision.metal", withExtension: "txt") else {
            throw CADFailure("ProVision shader resource is missing.")
        }
        shaderFolder = url.deletingLastPathComponent()
        commonSource = try String(contentsOf: url, encoding: .utf8)
        let library = try gpu.makeLibrary(source: commonSource, options: nil)
        let imageURL = url.deletingLastPathComponent().appendingPathComponent("Surfaces.png")
        atlas = try MTKTextureLoader(device: gpu).newTexture(
            URL: imageURL,
            options: [
                .SRGB: true, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft,
            ])
        garden = try MTKTextureLoader(device: gpu).newTexture(
            URL: shaderFolder.appendingPathComponent("Garden.png"),
            options: [
                .SRGB: true, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft,
            ])
        grounds = try MTKTextureLoader(device: gpu).newTexture(
            URL: shaderFolder.appendingPathComponent("Grounds.png"),
            options: [
                .SRGB: true, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft,
            ])
        let count = gpu.supportsTextureSampleCount(4) ? 4 : 1
        func pipeline(_ vertex: String, _ fragment: String, depthOnly: Bool = false) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.label = "ProVision · " + fragment
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.rasterSampleCount = depthOnly ? 1 : count
            d.depthAttachmentPixelFormat = depthOnly ? .depth32Float : VisionDevice.depthFormat
            if !depthOnly { d.stencilAttachmentPixelFormat = VisionDevice.depthFormat }
            if fragment == "countCrossings" { d.colorAttachments[0].writeMask = [] }
            if !depthOnly { d.colorAttachments[0].pixelFormat = VisionDevice.format }
            if fragment == "glazing" {
                let color = d.colorAttachments[0]!
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .sourceAlpha
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.sourceAlphaBlendFactor = .one
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try gpu.makeRenderPipelineState(descriptor: d)
        }
        func depth(_ enabled: Bool, write: Bool = true) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = enabled ? .lessEqual : .always
            d.isDepthWriteEnabled = enabled && write
            guard let s = gpu.makeDepthStencilState(descriptor: d) else {
                throw CADFailure("Cannot allocate a depth state.")
            }
            return s
        }
        func stencil(accumulate: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = accumulate ? .always : .lessEqual
            d.isDepthWriteEnabled = !accumulate
            func side(_ operation: MTLStencilOperation) -> MTLStencilDescriptor {
                let stencil = MTLStencilDescriptor()
                stencil.stencilCompareFunction = accumulate ? .always : .notEqual
                stencil.depthStencilPassOperation = accumulate ? operation : .keep
                return stencil
            }
            d.frontFaceStencil = side(.incrementWrap)
            d.backFaceStencil = side(.decrementWrap)
            guard let s = gpu.makeDepthStencilState(descriptor: d) else {
                throw CADFailure("Cannot allocate a section stencil.")
            }
            return s
        }
        self.gpu = gpu
        samples = count
        background = try pipeline("makeBackground", "drawBackground")
        surface = try pipeline("makeSurface", "shade")
        glazing = try pipeline("makeSurface", "glazing")
        line = try pipeline("makeEdge", "drawEdge")
        point = try pipeline("makeMarker", "drawMarker")
        shadow = try pipeline("makeShadow", "writeDepth", depthOnly: true)
        ambient = try pipeline("makeAmbient", "writeDepth", depthOnly: true)
        winding = try pipeline("makeWinding", "countCrossings")
        cap = try pipeline("makeCap", "shadeCap")
        accumulate = try stencil(accumulate: true)
        nonzero = try stencil(accumulate: false)
        test = try depth(true)
        glassDepth = try depth(true, write: false)
        overlay = try depth(false)
    }
}

struct RenderInput: Sendable {
    let scene: KernelScene
    let project: Project
    var settings: ViewSettings
    var selection: Selection?
    var interactive = false
    var lawnContext: F4 {
        guard settings.backdrop == .garden,
            let lawn = project.features.first(where: { $0.visible && $0.component?.category == .lawn })
        else { return .zero }
        return F4(lawn.finish.rgb, Float(lawn.origin.z + lawn.size.z - settings.camera.target.z - 2))
    }
}

private struct Buffers {
    let vertices, indices: MTLBuffer
    let lines: MTLBuffer?
    let indexCount, lineCount: Int
    init(_ canopy: Arbor, device: MTLDevice) throws {
        guard
            let v = canopy.vertices.withUnsafeBytes({ p in
                device.makeBuffer(bytes: p.baseAddress!, length: p.count, options: .storageModeShared)
            }),
            let i = canopy.indices.withUnsafeBytes({ p in
                device.makeBuffer(bytes: p.baseAddress!, length: p.count, options: .storageModeShared)
            })
        else { throw CADFailure("Cannot allocate a landscape instance.") }
        vertices = v
        indices = i
        indexCount = canopy.indices.count
        lines = nil
        lineCount = 0
    }

    init(_ mesh: PCMesh, device: MTLDevice) throws {
        func upload<T>(_ p: UnsafePointer<T>?, _ n: UInt32) throws -> MTLBuffer {
            guard let p, n > 0,
                let b = device.makeBuffer(
                    bytes: p, length: Int(n) * MemoryLayout<T>.stride, options: .storageModeShared)
            else { throw CADFailure("Unable to allocate shared Metal storage.") }
            return b
        }
        vertices = try upload(mesh.vertices, mesh.vertexCount)
        indices = try upload(mesh.indices, mesh.indexCount)
        lines = mesh.lineCount > 0 ? try upload(mesh.lines, mesh.lineCount) : nil
        indexCount = Int(mesh.indexCount)
        lineCount = Int(mesh.lineCount)
    }
    func triangles(_ encoder: MTLRenderCommandEncoder) {
        encoder.setVertexBuffer(vertices, offset: 0, index: 0)
        encoder.drawIndexedPrimitives(
            type: .triangle, indexCount: indexCount, indexType: .uint32, indexBuffer: indices, indexBufferOffset: 0)
    }
}

private struct Draw {
    let buffers: Buffers
    let sample: MTLTexture?
    var part: PartUniforms
    var edges: Bool
    var marker: Bool
    var foliage: Bool
}
private struct ShadowKey: Equatable {
    var generations: [UInt64]
    var section: Double?
    var mood: LightMood
    var rotation: Double
}

/// Single owner. Used by an MTKView on the main actor or by one isolated
/// background export task. Only immutable pipelines cross renderers.
final class ProVision {
    let device: VisionDevice
    private let queue: MTLCommandQueue
    private var textures: [UUID: (Data, MTLTexture)] = [:]
    private var storage: [UInt64: Buffers] = [:]
    private var greenery: [UInt32: Buffers] = [:]
    private var visibleKeys: [UInt64] = []
    private var shadowKey: ShadowKey?
    private var shadowMap: MTLTexture?
    private var ambientMap: MTLTexture?
    private var draws: [Draw] = []
    private var glass: [Draw] = []
    private var generations: [UInt64] = []

    init(device: VisionDevice) throws {
        self.device = device
        guard let queue = device.gpu.makeCommandQueue(maxCommandBufferCount: 3) else {
            throw CADFailure("Cannot create Metal command queue.")
        }
        self.queue = queue
    }
    func purge() {
        textures.removeAll()
        storage.removeAll()
        greenery.removeAll()
        draws.removeAll()
        glass.removeAll()
        visibleKeys.removeAll()
        ambientMap = nil
        shadowMap = nil
        shadowKey = nil
    }
    private func contacts(_ target: MTLTexture) throws -> MTLTexture {
        let w = max(1, target.width / 2)
        let h = max(1, target.height / 2)
        if let ambientMap, ambientMap.width == w, ambientMap.height == h { return ambientMap }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let t = device.gpu.makeTexture(descriptor: d) else { throw CADFailure("Cannot allocate contact depth.") }
        ambientMap = t
        return t
    }

    private func shadowTexture() throws -> MTLTexture {
        if let shadowMap { return shadowMap }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float, width: 1536, height: 1536, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        guard let t = device.gpu.makeTexture(descriptor: d) else {
            throw CADFailure("Cannot allocate ProVision shadow map.")
        }
        shadowMap = t
        return t
    }

    private func prepare(_ input: RenderInput) throws {
        draws.removeAll(keepingCapacity: true)
        glass.removeAll(keepingCapacity: true)
        generations.removeAll(keepingCapacity: true)
        if !textures.isEmpty {
            let ids = Set((input.project.samples ?? []).map(\.id))
            textures = textures.filter { ids.contains($0.key) }
        }
        let camera = input.settings.camera
        let wire = input.settings.style == .wire
        let visible = input.project.features.lazy.filter(\.visible)
        let garden = input.settings.style == .photograph && input.settings.section == nil
        var plantCount = 0
        for f in visible {
            guard let b = input.scene.body(f.id) else { throw CADFailure("Missing visible body.") }
            generations.append(b.generation)
            if f.component?.category.plant == true { plantCount += 1 }
        }
        if visibleKeys != generations {
            let live = Set(generations)
            storage = storage.filter { live.contains($0.key / 2) }
            visibleKeys = generations
        }
        generations.removeAll(keepingCapacity: true)
        for f in visible {
            guard let b = input.scene.body(f.id) else {
                throw CADFailure("Geometry and feature history are out of sync.")
            }
            let lod = input.interactive && b.draft.indexCount < b.fine.indexCount
            let key = b.generation * 2 + (lod ? 1 : 0)
            let buffers: Buffers
            let compact = plantCount > 32
            let foliage = garden && f.component?.category.plant == true && input.selection?.id != f.id
            if foliage, let source = Arbor.mesh(for: f, compact: compact) {
                let kind = f.operation.rawValue * 2 + (compact ? 1 : 0)
                if let cached = greenery[kind] {
                    buffers = cached
                } else {
                    buffers = try Buffers(source, device: device.gpu)
                    greenery[kind] = buffers
                }
            } else if let existing = storage[key] {
                buffers = existing
            } else {
                buffers = try Buffers(lod ? b.draft : b.fine, device: device.gpu)
                storage[key] = buffers
            }
            let clear = garden && f.finish.pattern == .glass && f.finish.sampleID == nil
            if !clear { generations.append(foliage ? (b.generation * 2 | (1 << 63)) : key) }
            let selection = input.selection?.id == f.id ? input.selection : nil
            let face: Float = selection?.filter == .face ? Float(selection!.element) : -1
            let edge: Float = selection?.filter == .edge ? Float(selection!.element) : -1
            var marker = F4.zero
            if let s = selection, s.filter == .vertex, s.element >= 0, s.element < Int(b.cornerCount) {
                let p = b.corners[s.element].value
                if p.z <= (input.settings.section ?? .infinity) { marker = F4(F3(p - camera.target), 1) }
            }
            var sample: MTLTexture?
            if let id = f.finish.sampleID {
                guard let image = input.project.samples?.first(where: { $0.id == id }) else {
                    throw CADFailure("Missing sample.")
                }
                if let (data, existing) = textures[id], data == image.data {
                    sample = existing
                } else {
                    let custom = try MTKTextureLoader(device: device.gpu).newTexture(
                        data: image.data,
                        options: [.SRGB: true, .generateMipmaps: true, .origin: MTKTextureLoader.Origin.topLeft])
                    textures[id] = (image.data, custom)
                    sample = custom
                }
            }
            var uniforms = PartUniforms.make(f, body: b, camera: camera)
            uniforms.offset.w = selection != nil ? 1 : 0
            uniforms.finish.y = face
            uniforms.finish.z = edge
            uniforms.finish.w = wire ? 1 : 0
            uniforms.marker = marker
            let draw = Draw(
                buffers: buffers, sample: sample, part: uniforms,
                edges: selection != nil || input.settings.style == .edged || wire, marker: marker.w == 1,
                foliage: foliage)
            if clear { glass.append(draw) } else { draws.append(draw) }
        }
        if !glass.isEmpty {
            let axis = F4(F3(camera.outward), 0)
            glass.sort { simd_dot($0.part.offset, axis) < simd_dot($1.part.offset, axis) }
        }
    }

    func render(
        _ input: RenderInput, pass: MTLRenderPassDescriptor, size: CGSize,
        drawable: MTLDrawable? = nil, completion: (@Sendable (String?) -> Void)? = nil
    ) throws -> MTLCommandBuffer {
        guard size.width > 0 && size.height > 0, let command = queue.makeCommandBuffer() else {
            throw CADFailure("Unable to begin Metal frame.")
        }
        try prepare(input)
        let bounds = Extents(scene: input.scene, project: input.project)
        let settings = input.settings
        let camera = settings.camera
        let shadows = settings.shadows && settings.style != .wire && !draws.isEmpty
        let contact = shadows && !input.interactive
        var frame = FrameUniforms.make(
            settings: settings, bounds: bounds, size: size, shadows: shadows, contact: contact)
        frame.grounds = input.lawnContext
        let lamps = PanelLamp.all(for: input)
        frame.axes.z = Float(lamps.count)
        let panelBuffer = lamps.isEmpty ? [PanelLamp.dummy] : lamps
        let perspective = camera.perspective
        let section = frame.clip.w
        let shadow = try shadowTexture()
        let key = ShadowKey(
            generations: generations, section: settings.section, mood: settings.mood, rotation: settings.sunRotation)
        func setup(_ encoder: MTLRenderCommandEncoder) {
            encoder.setFrontFacing(.counterClockwise)
            encoder.setDepthStencilState(device.test)
            encoder.setVertexBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&frame, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        }
        func parts(_ e: MTLRenderCommandEncoder, depthOnly: Bool, twoSided: Bool = false) {
            for var draw in draws {
                if draw.foliage && !twoSided { e.setCullMode(.none) }
                e.setVertexBytes(&draw.part, length: MemoryLayout<PartUniforms>.stride, index: 2)
                if !depthOnly {
                    e.setFragmentBytes(&draw.part, length: MemoryLayout<PartUniforms>.stride, index: 2)
                    e.setFragmentTexture(draw.sample ?? device.atlas, index: 3)
                }
                draw.buffers.triangles(e)
                if draw.foliage && !twoSided { e.setCullMode(.back) }
            }
        }
        if shadows && shadowKey != key {
            let p = MTLRenderPassDescriptor()
            p.depthAttachment.texture = shadow
            p.depthAttachment.clearDepth = 1
            p.depthAttachment.loadAction = .clear
            p.depthAttachment.storeAction = .store
            guard let e = command.makeRenderCommandEncoder(descriptor: p) else {
                throw CADFailure("Shadow pass failed.")
            }
            setup(e)
            e.setRenderPipelineState(device.shadow)
            e.setDepthBias(0.5, slopeScale: 1.2, clamp: 0.005)
            parts(e, depthOnly: true, twoSided: true)
            e.endEncoding()
        }
        var ambient = shadow
        if contact, let target = pass.colorAttachments[0].texture {
            ambient = try contacts(target)
            let depth = MTLRenderPassDescriptor()
            depth.depthAttachment.texture = ambient
            depth.depthAttachment.loadAction = .clear
            depth.depthAttachment.storeAction = .store
            depth.depthAttachment.clearDepth = 1
            guard let e = command.makeRenderCommandEncoder(descriptor: depth) else {
                throw CADFailure("Contact pass failed.")
            }
            setup(e)
            e.setRenderPipelineState(device.ambient)
            e.setCullMode(.back)
            parts(e, depthOnly: true)
            e.endEncoding()
        }
        pass.stencilAttachment.texture = pass.depthAttachment.texture
        pass.stencilAttachment.loadAction = .clear
        pass.stencilAttachment.storeAction = .dontCare
        pass.stencilAttachment.clearStencil = 0
        guard let e = command.makeRenderCommandEncoder(descriptor: pass) else {
            throw CADFailure("Viewport render pass failed.")
        }
        setup(e)
        e.setFragmentTexture(shadow, index: 0)
        e.setFragmentTexture(device.atlas, index: 1)
        e.setFragmentTexture(ambient, index: 2)
        e.setFragmentTexture(device.garden, index: 4)
        e.setFragmentTexture(device.grounds, index: 5)
        panelBuffer.withUnsafeBytes { p in
            e.setFragmentBytes(p.baseAddress!, length: p.count, index: 5)
        }
        e.setDepthStencilState(device.overlay)
        e.setRenderPipelineState(device.background)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        if settings.style != .wire {
            e.setDepthStencilState(device.test)
            e.setRenderPipelineState(device.surface)
            e.setCullMode(.back)
            parts(e, depthOnly: false)
            if !glass.isEmpty {
                e.setRenderPipelineState(device.glazing)
                e.setDepthStencilState(device.glassDepth)
                for var pane in glass {
                    e.setVertexBytes(&pane.part, length: MemoryLayout<PartUniforms>.stride, index: 2)
                    e.setFragmentBytes(&pane.part, length: MemoryLayout<PartUniforms>.stride, index: 2)
                    pane.buffers.triangles(e)
                }
            }
            e.setCullMode(.none)
            let lookingDown =
                perspective ? camera.outward.z * camera.distance > Double(section) : camera.outward.z > 1e-5
            if settings.section != nil && lookingDown {
                e.setStencilReferenceValue(0)
                e.setRenderPipelineState(device.winding)
                e.setDepthStencilState(device.accumulate)
                parts(e, depthOnly: true)
                e.setRenderPipelineState(device.cap)
                e.setDepthStencilState(device.nonzero)
                e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
                e.setDepthStencilState(device.test)
            }
        }
        e.setRenderPipelineState(device.line)
        for var draw in draws where draw.edges {
            guard let lines = draw.buffers.lines else { continue }
            e.setVertexBytes(&draw.part, length: MemoryLayout<PartUniforms>.stride, index: 2)
            e.setFragmentBytes(&draw.part, length: MemoryLayout<PartUniforms>.stride, index: 2)
            e.setVertexBuffer(lines, offset: 0, index: 0)
            e.drawPrimitives(type: .line, vertexStart: 0, vertexCount: draw.buffers.lineCount)
        }
        e.setDepthStencilState(device.overlay)
        e.setRenderPipelineState(device.point)
        for var draw in draws where draw.marker {
            e.setVertexBytes(&draw.part, length: MemoryLayout<PartUniforms>.stride, index: 2)
            e.drawPrimitives(type: .point, vertexStart: 0, vertexCount: 1)
        }
        e.endEncoding()
        if let drawable { command.present(drawable) }
        if let completion { command.addCompletedHandler { command in completion(command.error?.localizedDescription) } }
        command.commit()
        if shadows { shadowKey = key }
        return command
    }

    /// MSAA offscreen attachment. Photos share the exact live render path.
    func offscreen(width: Int, height: Int) throws -> (MTLRenderPassDescriptor, MTLTexture) {
        try check(
            (1...4096).contains(width) && (1...4096).contains(height) && width * height <= 9_000_000,
            "Photo size exceeds render budget.")
        func texture(_ format: MTLPixelFormat, _ samples: Int, shared: Bool) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: format, width: width, height: height, mipmapped: false)
            d.textureType = samples == 1 ? .type2D : .type2DMultisample
            d.sampleCount = samples
            d.usage = .renderTarget
            d.storageMode = shared ? .shared : .private
            guard let texture = device.gpu.makeTexture(descriptor: d) else {
                throw CADFailure("Insufficient memory for photo.")
            }
            return texture
        }
        let pass = MTLRenderPassDescriptor()
        let image = try texture(VisionDevice.format, 1, shared: true)
        let color = pass.colorAttachments[0]!
        color.loadAction = .clear
        color.texture = device.samples == 1 ? image : try texture(VisionDevice.format, device.samples, shared: false)
        color.storeAction = device.samples == 1 ? .store : .multisampleResolve
        if device.samples > 1 { color.resolveTexture = image }
        pass.depthAttachment.texture = try texture(VisionDevice.depthFormat, device.samples, shared: false)
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        return (pass, image)
    }
    func photo(_ input: RenderInput, width: Int, height: Int) throws -> CGImage {
        let (pass, texture) = try offscreen(width: width, height: height)
        let command = try render(input, pass: pass, size: CGSize(width: width, height: height))
        command.waitUntilCompleted()
        if let failure = command.error { throw failure }
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { bytes in
            texture.getBytes(
                bytes.baseAddress!, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        }
        let info = CGBitmapInfo.byteOrder32Little.union(
            CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue))
        guard let provider = CGDataProvider(data: data as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info, provider: provider, decode: nil,
                shouldInterpolate: true, intent: .defaultIntent)
        else { throw CADFailure("Cannot read the rendered image.") }
        return image
    }
    static func png(_ image: CGImage) throws -> Data {
        let output = NSMutableData()
        guard let encoder = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            throw CADFailure("PNG encoder unavailable.")
        }
        CGImageDestinationAddImage(encoder, image, nil)
        try check(CGImageDestinationFinalize(encoder), "Failed to encode the photo.")
        return output as Data
    }
}

extension FrameUniforms {
    static func make(settings: ViewSettings, bounds: Extents, size: CGSize, shadows: Bool, contact: Bool)
        -> FrameUniforms
    {
        let camera = settings.camera
        let pivot = camera.target
        let step = camera.gridStep(height: size.height)
        let far = camera.depthRange(bounds) + (camera.perspective ? camera.distance : 0)
        let half = Float(camera.span / 2)
        let section = Float(settings.section.map { $0 - pivot.z } ?? 1e11)
        let color: Float
        switch settings.backdrop {
        case .midnight: color = 0
        case .paper: color = 1
        case .slate: color = 2
        case .garden: color = 3
        }
        let room = settings.room
        let low = room?.low ?? Point2(bounds.lo.x, bounds.lo.y)
        let high = room?.high ?? Point2(bounds.hi.x, bounds.hi.y)
        let baseSun = settings.mood.sunDirection
        let angle = Float(settings.sunRotation * .pi / 180)
        let direction = F3(
            cos(angle) * baseSun.x - sin(angle) * baseSun.y, sin(angle) * baseSun.x + cos(angle) * baseSun.y, baseSun.z)
        return FrameUniforms(
            right: F4(F3(camera.right), half * Float(size.width / size.height)), up: F4(F3(camera.up), half),
            eye: F4(F3(camera.outward), Float(camera.distance)),
            clip: F4(
                Float(camera.walkDistance == nil ? camera.distance * 0.001 : 8), Float(far), camera.perspective ? 1 : 0,
                section),
            floor: F4(
                Float(pivot.x.remainder(dividingBy: step)), Float(pivot.y.remainder(dividingBy: step)),
                Float(min(0, bounds.lo.z) - pivot.z), Float(step)),
            options: F4(settings.grid ? 1 : 0, color, shadows ? 1 : 0, Float(settings.exposure)),
            light: F4(direction, Float(bounds.radius * 1.07)),
            center: F4(F3(bounds.center - pivot), 0.00047),
            axes: F4(Float(pivot.x), Float(pivot.y), 15, contact ? 1 : 0),
            sun: settings.mood.sunlight, sky: settings.mood.sky,
            room: F4(
                Float((room?.floor ?? 0) - pivot.z), Float((room?.ceiling ?? 0) - pivot.z),
                room?.ceiling == nil ? 0 : 1, room?.previewFloor == true ? 1 : 0),
            footprint: F4(
                Float(low.x - pivot.x), Float(low.y - pivot.y), Float(high.x - pivot.x), Float(high.y - pivot.y)),
            grounds: .zero)
    }
}
extension PartUniforms {
    static func make(_ f: Feature, body: PCBody, camera: Camera, textureIndex: Int = 0) -> PartUniforms {
        let yaw = f.component?.category.plant == true ? Arbor.angle(f) : f.radians
        let angle = (f.finish.grainAngle ?? 0) * .pi / 180
        let texture = F4(
            f.finish.sampleID == nil ? Float((f.finish.pattern ?? .smooth).rawValue) : 12,
            Float(f.finish.repeatMM ?? 1000), Float(sin(yaw)), Float(cos(yaw)))
        let grain = F4(Float(sin(angle)), Float(cos(angle)), Float(f.id % 811) / 811, Float(textureIndex))
        let half = F3(f.size * f.scale * 0.5)
        // Positive W is a display bevel. Negative W is trunk height for
        // planting envelopes, which have no bevel.
        let radius: Float
        switch f.operation {
        case .tree: radius = -0.76 * half.z
        case .shrub: radius = -0.10 * half.z
        case .block: radius = min(1.6, max(0, half.min()) * 0.12)
        default: radius = 0
        }
        return PartUniforms(
            offset: F4(F3(body.origin.value - camera.target), 0),
            color: F4(f.finish.rgb, f.finish.metal), finish: F4(f.finish.roughness, -1, -1, 0),
            marker: .zero, texture: texture, grain: grain, extent: F4(half, radius), lamp: PanelLamp.emission(f))
    }
}

/// A horizontal rectangular or disk emitter follows the lower face of a
/// modeled part. Intensities are presentation multipliers, not IES data.
struct PanelLamp {
    var center: F4
    var axes: F4
    var energy: F4
    static let dummy = PanelLamp(center: .zero, axes: .zero, energy: .zero)
    static func emission(_ f: Feature) -> F4 {
        guard let strength = f.downlight else { return .zero }
        let shapeArea = f.operation == .cylinder ? Double.pi * f.size.x * f.size.x : f.size.x * f.size.y
        let area = Float(shapeArea * f.scale * f.scale)
        let radiance = min(48, Float(strength) * 680000 / max(area, 1))
        return F4(radiance, radiance * 0.78, radiance * 0.54, area)
    }
    static func all(for input: RenderInput) -> [PanelLamp] {
        input.project.features.compactMap { f -> PanelLamp? in
            guard f.visible, f.downlight != nil, f.origin.z <= (input.settings.section ?? .infinity) else { return nil }
            let disk = f.operation == .cylinder
            let x = disk ? f.size.x : f.size.x / 2
            let y = disk ? x : f.size.y / 2
            let u = f.direction
            let light = emission(f)
            return PanelLamp(
                center: F4(F3(f.origin - input.settings.camera.target), disk ? 1 : 0),
                axes: F4(Float(u.x), Float(u.y), Float(x * f.scale), Float(y * f.scale)),
                energy: F4(light.x * light.w, light.y * light.w, light.z * light.w, 0))
        }
    }
}
