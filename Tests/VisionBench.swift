import Foundation
import Metal

@main
struct VisionBench {
    static func main() async throws {
        let t0 = ContinuousClock.now
        let device = try VisionDevice(source: URL(fileURLWithPath: "ProCAD/ProVision/ProVision.metal.txt"))
        print(
            "ProVision · \(device.gpu.name) · \(device.samples)× MSAA · pipelines \(t0.duration(to:.now).milliseconds.display(2)) ms"
        )
        let pattern = Project.bearing
        var model = Project(name: "Fixture array")
        for i in 0..<12 {
            for source in pattern.features {
                var part = source
                part.id = PartID(model.features.count + 1)
                part.group = nil
                part.origin += Point3(Double(i % 4) * 165, Double(i / 4) * 138, 0)
                model.features.append(part)
            }
        }
        let scene = try KernelScene.evaluate(model)
        let triangles = scene.bodies.reduce(0) { $0 + Int($1.fine.indexCount) / 3 }
        let draft = scene.bodies.reduce(0) { $0 + Int($1.draft.indexCount) / 3 }
        print(
            "\(model.features.count) bodies, \(triangles) fine / \(draft) interactive triangles, \(scene.elapsed.milliseconds.display(2)) ms build"
        )
        let bounds = Extents(scene: scene, project: model)
        for (w, h) in [(1440, 900), (1920, 1080)] {
            for interactive in [true, false] {
                try autoreleasepool {
                    let renderer = try ProVision(device: device)
                    var input = RenderInput(
                        scene: scene, project: model, settings: ViewSettings(), interactive: interactive)
                    input.settings.camera.fit(bounds, aspect: Double(w) / Double(h))
                    let (pass, _) = try renderer.offscreen(width: w, height: h)
                    let size = CGSize(width: w, height: h)
                    let samples = 120
                    func run(_ command: MTLCommandBuffer) throws {
                        command.waitUntilCompleted()
                        if let error = command.error { throw error }
                    }
                    for _ in 0..<8 { try run(renderer.render(input, pass: pass, size: size)) }
                    var gpu = [Double]()
                    var cpu = [Double]()
                    let before = ContinuousClock.now
                    for _ in 0..<samples {
                        try autoreleasepool {
                            input.settings.camera.azimuth += 0.01
                            let start = ContinuousClock.now
                            let cmd = try renderer.render(input, pass: pass, size: size)
                            cpu.append(start.duration(to: .now).milliseconds)
                            try run(cmd)
                            gpu.append((cmd.gpuEndTime - cmd.gpuStartTime) * 1000)
                        }
                    }
                    let wall = before.duration(to: .now).milliseconds / Double(samples)
                    gpu.sort()
                    cpu.sort()
                    print(
                        "\(w)×\(h) \(interactive ? "interactive" : "fine")  CPU p50 \(cpu[60].display()) ms  GPU p50 \(gpu[60].display()) ms p95 \(gpu[113].display()) ms  serialized mean \(wall.display()) ms  \((1000/wall).display(1)) frames/s  Metal \((Double(device.gpu.currentAllocatedSize)/1_048_576).display(1)) MiB"
                    )
                }
            }
        }
        let house = try Project.juniper()
        let world = try KernelScene.evaluate(house)
        let settings = ViewSettings.exterior(bounds: Extents(scene: world, project: house), aspect: 16 / 9)
        var input = RenderInput(scene: world, project: house, settings: settings, interactive: true)
        let route = try ClientRoute(project: house, scene: world, stations: house.stations!, speed: 1760, pause: 1.15)
        let renderer = try ProVision(device: device)
        let (pass, _) = try renderer.offscreen(width: 1920, height: 1080)
        var gpu = [Double]()
        var cpu = [Double]()
        let live = ContinuousClock.now
        for k in 0..<180 {
            try autoreleasepool {
                let v = route.pose(at: route.duration * Double(k) / 179)
                input.settings.camera = .walking(v, level: route.plan.eyeLevel(at: v.position))
                let start = ContinuousClock.now
                let cmd = try renderer.render(input, pass: pass, size: CGSize(width: 1920, height: 1080))
                cpu.append(start.duration(to: .now).milliseconds)
                cmd.waitUntilCompleted()
                if let error = cmd.error { throw error }
                gpu.append((cmd.gpuEndTime - cmd.gpuStartTime) * 1000)
            }
        }
        let avg = live.duration(to: .now).milliseconds / 180
        gpu.sort()
        cpu.sort()
        print(
            "Juniper matched route 1920×1080 180 frames CPU p50 \(cpu[90].display(3)) ms GPU p50 \(gpu[90].display(3)) ms p95 \(gpu[170].display(3)) ms serialized mean \(avg.display(3)) ms"
        )
        let photo = Radiance()
        input.interactive = false
        if device.gpu.supportsRaytracing {
            let start = ContinuousClock.now
            _ = try await photo.photo(input, device: device, width: 1024, height: 640, samples: 24)
            print(
                "Juniper 1024×640 at 24 spp including accelerator \(start.duration(to:.now).milliseconds.display(1)) ms"
            )
            let allocated = device.gpu.currentAllocatedSize
            let snapshot = input
            let job = Task.detached {
                try await photo.photo(snapshot, device: device, width: 3200, height: 2000, samples: 256)
            }
            try await Task.sleep(for: .milliseconds(240))
            let cancel = ContinuousClock.now
            let peak = device.gpu.currentAllocatedSize
            job.cancel()
            do {
                _ = try await job.value
                throw CADFailure("Image export did not stop")
            } catch is CancellationError {}
            let delay = cancel.duration(to: .now).milliseconds
            let after = device.gpu.currentAllocatedSize
            print(
                "3200×2000 cancellation \(delay.display(1)) ms Metal MiB before/during/after \([allocated,peak,after].map{(Double($0)/1_048_576).display(1)})"
            )
        }
    }
}
