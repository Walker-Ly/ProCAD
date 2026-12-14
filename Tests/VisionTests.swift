import Foundation
import Metal
import simd

@main
struct VisionTests {
    static func main() async throws {
        let source = URL(fileURLWithPath: "ProCAD/ProVision/ProVision.metal.txt")
        let start = ContinuousClock.now
        let device = try VisionDevice(source: source)
        let renderer = try ProVision(device: device)
        print(
            "ProVision \(device.gpu.name), \(device.samples)× MSAA. Create device and pipelines \(start.duration(to:.now))"
        )
        let project = Project.bearing
        let scene = try KernelScene.evaluate(project)
        let bounds = Extents(scene: scene, project: project)
        var settings = ViewSettings()
        settings.camera.fit(bounds, aspect: 1.35)
        let size = CGSize(width: 1080, height: 800)
        for perspective in [false, true] {
            var camera = settings.camera
            camera.perspective = perspective
            for angle in Angle.allCases {
                camera.look(angle)
                camera.fit(bounds, aspect: size.width / size.height)
                var valid = true
                bounds.corners { p in
                    guard let screen = camera.project(p, size: size), CGRect(origin: .zero, size: size).contains(screen)
                    else {
                        valid = false
                        return
                    }
                    let (o, d) = camera.ray(at: screen, size: size, bounds: bounds)
                    if simd_length(simd_cross(o - p, d)) > 1e-7 { valid = false }
                }
                try check(valid, "Camera projection round trip failed.")
            }
        }
        var input = RenderInput(scene: scene, project: project, settings: settings)
        for i in 0..<4 {
            input.settings = settings
            if i == 1 {
                input.settings.style = .edged
                input.settings.camera.perspective = true
                input.selection = Selection(id: project.features[2].id, filter: .face, element: 3)
            } else if i == 2 {
                input.selection = nil
                input.settings.style = .wire
                input.settings.backdrop = .paper
            } else if i == 3 {
                input.settings.section = 37
                input.settings.backdrop = .slate
            }
            let image = try renderer.photo(input, width: 1080, height: 800)
            let data = try ProVision.png(image)
            try check(data.count > 10000, "Blank image")
            try data.write(to: URL(fileURLWithPath: ".build/vision-\(i).png"))
        }
        let site = Project.courtyard
        let validation = try KernelScene.evaluate(site)
        settings.camera.fit(Extents(scene: validation, project: site), aspect: 1.35)
        let appView = RenderInput(scene: validation, project: site, settings: settings)
        let output = try renderer.photo(appView, width: 1080, height: 800)
        try ProVision.png(output).write(to: URL(fileURLWithPath: ".build/courtyard.png"))
        let kitchen = try Project.showroom()
        let cooking = try KernelScene.evaluate(kitchen)
        settings = .presentation(bounds: Extents(scene: cooking, project: kitchen), aspect: 1.6)
        for (i, look) in (kitchen.looks ?? []).enumerated() {
            let model = look.apply(to: kitchen)
            let view = RenderInput(scene: cooking, project: model, settings: settings)
            let render = try renderer.photo(view, width: 1440, height: 900)
            try ProVision.png(render).write(to: URL(fileURLWithPath: ".build/kitchen-\(i).png"))
        }
        let a = RenderInput(scene: cooking, project: kitchen, settings: settings)
        let b = RenderInput(scene: cooking, project: kitchen.looks![1].apply(to: kitchen), settings: settings)
        let comparison = try await PresentationRenderer().comparison(
            a, b, labels: ["Warm walnut", "Oak & sage"], device: device)
        try check(comparison.count > 100000, "Missing presentation pixels")
        try comparison.write(to: URL(fileURLWithPath: ".build/comparison.png"))
        let swatch = try SurfaceSample.make(
            Data(contentsOf: source.deletingLastPathComponent().appendingPathComponent("Surfaces.png")), name: "Sample")
        var embedded = kitchen.styled([.counter: swatch.finish()])
        embedded.samples = [swatch]
        let proof = try renderer.photo(
            RenderInput(scene: cooking, project: embedded, settings: settings), width: 640, height: 400)
        let ref = try renderer.photo(a, width: 640, height: 400)
        let changed = try ProVision.png(proof) != ProVision.png(ref)
        try check(changed, "Custom material must change the rendered pixels")
        print("ProVision camera, photo and GPU smoke tests passed")
    }
}
