import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

@main
struct RadianceTests {
    static func main() async throws {
        let source = URL(fileURLWithPath: "ProCAD/ProVision/ProVision.metal.txt")
        let device = try VisionDevice(source: source)
        let still = Radiance()
        let live = try ProVision(device: device)
        let width = Int(CommandLine.arguments.dropFirst().first ?? "832") ?? 832
        let samples = Int(CommandLine.arguments.dropFirst(2).first ?? "12") ?? 12
        let height = width * 5 / 8
        let cases = Set(CommandLine.arguments.dropFirst(3))
        print("Radiance · \(device.gpu.name) · \(width)×\(height) · \(samples) samples")
        let drawing = try PlanDrawing.read(url: URL(fileURLWithPath: "Examples/Studio.dxf"))
        let walls = drawing.segments.filter { $0.layer == drawing.preferredLayer }
        let reviewed = DoorGap.suggestions(walls, scale: 1)
        try check(reviewed.count == 5, "The walkthrough sample needs five reviewed doors.")
        let imported = try drawing.model(
            from: walls, scale: 1, height: 2700, thickness: 150, slab: true, options: true,
            keepReference: true, doors: Set(reviewed.map(\.id)))
        let kitchen = try Project.showroom()
        for (name, project) in [
            ("kitchen", kitchen), ("plan", imported), ("courtyard", Project.courtyard), ("bearing", Project.bearing),
            ("juniper", try Project.juniper()),
        ] {
            let model = try KernelScene.evaluate(project)
            let bounds = Extents(scene: model, project: project)
            var renders = [String: CGImage]()
            var view = ViewSettings.presentation(bounds: bounds, aspect: 1.6)
            if name == "juniper" { view = .exterior(bounds: bounds, aspect: 1.6) }
            func snap(_ title: String, _ project: Project, _ settings: ViewSettings) async throws {
                if !cases.isEmpty && !cases.contains(title) { return }
                let input = RenderInput(scene: model, project: project, settings: settings)
                let fast = try live.photo(input, width: width, height: height)
                let root = URL(fileURLWithPath: ".build", isDirectory: true)
                try ProVision.png(fast).write(to: root.appendingPathComponent("live-\(title).png"))
                let start = ContinuousClock.now
                let photo = try await still.photo(input, device: device, width: width, height: height, samples: samples)
                let dt = start.duration(to: .now).milliseconds
                print("\(title) · \(dt.display(1)) ms (\((dt/Double(samples)).display(1)) ms/sample including setup)")
                let data = try ProVision.png(photo)
                try check(
                    data.count > 5000 && photo.width == width && photo.height == height,
                    "Blank or incorrect image dimensions")
                renders[title] = photo
                try data.write(to: root.appendingPathComponent("ray-\(title).png"))
            }
            if name != "plan" { try await snap(name, project, view) }
            if let level = project.building?.levels.first {
                let walk = try WalkPlan(project: project, scene: model, level: level)
                let start = try project.stations?.first?.pose ?? walk.start()
                view.camera = .walking(start, level: level)
                view.room = RoomPreview(plan: walk, canopy: true)
                view.backdrop = .garden
                view.grid = false
                try await snap(name + "-walk", project, view)
                if name == "juniper" {
                    for (i, station) in (project.stations ?? []).enumerated().dropFirst() {
                        var v = view
                        v.camera = .walking(station.pose, level: level)
                        try await snap("juniper-" + String(i), project, v)
                    }
                }
                if name == "kitchen" {
                    var portrait = view
                    var pose = start
                    pose.pitch = -0.093
                    pose.yaw = 1.985
                    pose.position = Point2(1530, -2860)
                    pose.fieldOfView = 53
                    portrait.camera = .walking(pose, level: level)
                    try await snap("gallery", project, portrait)
                    portrait.mood = .late
                    try await snap("gallery-late", project, portrait)
                }
                if let look = project.looks?.dropFirst().first {
                    let alternative = look.apply(to: project)
                    try await snap(name + "-option", alternative, view)
                    if let first = renders[name + "-walk"], let second = renders[name + "-option"] {
                        let quote = FinishComparison(a: project, b: alternative, scene: model)
                        try check(
                            quote.delta != nil && quote.delta != 0 && quote.exampleCount > 0, "Incorrect price delta")
                        let labels = [project.looks![0].name, look.name]
                        try selectionTests(
                            project: project, comparison: quote, labels: labels, images: [first, second], name: name)
                        let comparison = try PresentationRenderer.sheet(first, second, labels: labels, costs: quote)
                        guard let src = CGImageSourceCreateWithData(comparison as CFData, nil),
                            let im = CGImageSourceCreateImageAtIndex(src, 0, nil)
                        else { throw CADFailure("Comparison is not an image.") }
                        try check(im.width == 3220 && im.height == 1192, "Comparison sheet size")
                        let root = URL(fileURLWithPath: ".build", isDirectory: true)
                        try comparison.write(to: root.appendingPathComponent("options-" + name + ".png"))
                        try quote.csv(labels: (labels[0], labels[1])).write(
                            to: root.appendingPathComponent("options-" + name + ".csv"))
                        var example = project
                        if example.stations == nil {
                            example.stations = [ViewStation(name: "Start", level: level.id, pose: start)]
                        }
                        if name == "plan" {
                            for (room, center, rotation) in [
                                ("West", Point2(-4050, -2500), 0.7), ("East", Point2(3820, 1730), -2.32),
                            ] {
                                try check(walk.allows(center), "Example station is blocked")
                                example.stations?.append(
                                    ViewStation(
                                        name: room, level: level.id, pose: WalkPose(position: center, yaw: rotation)))
                            }
                        }
                        let bytes = try Folio.encode(example)
                        let roundtrip = try Folio.decode(bytes)
                        try check(example == roundtrip, "Example round trip")
                        try bytes.write(to: root.appendingPathComponent("walk-" + name + ".procad"))
                    }
                }
            }
        }
        if cases.isEmpty {
            let sample = try KernelScene.evaluate(kitchen)
            let settings = ViewSettings.presentation(bounds: Extents(scene: sample, project: kitchen), aspect: 1.6)
            let frame = RenderInput(scene: sample, project: kitchen, settings: settings)
            let active = Task {
                try await still.photo(frame, device: device, width: 1600, height: 1000, samples: 256)
            }
            try await Task.sleep(for: .milliseconds(200))
            let cancelTime = ContinuousClock.now
            active.cancel()
            do {
                _ = try await active.value
                throw CADFailure("Photographic work failed to cancel.")
            } catch is CancellationError {
                print("Canceled 1600 × 1000 export in \(cancelTime.duration(to:.now).milliseconds.display(1)) ms")
            }
            let next = try await still.photo(frame, device: device, width: 512, height: 320, samples: 4)
            try check(next.width == 512, "No image after cancellation")
        }
    }
}
