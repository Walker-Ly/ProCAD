import AVFoundation
import CoreGraphics
import Foundation
import ImageIO

@main
struct FilmTests {
    static func main() async throws {
        let long = CommandLine.arguments.contains("--full")
        let house = try Folio.decode(Folio.read(URL(fileURLWithPath: "Examples/Juniper House.procad")))
        let scene = try KernelScene.evaluate(house)
        let vision = try VisionDevice(source: URL(fileURLWithPath: "ProCAD/ProVision/ProVision.metal.txt"))
        let alt = house.looks![1].apply(to: house)
        let settings = ViewSettings.exterior(bounds: Extents(scene: scene, project: house), aspect: 16 / 9)
        let full = house.stations!
        let stops = long ? full : [full[0], full[0]]
        let route = try ClientRoute(
            project: house, scene: scene, stations: stops, speed: 1760, pause: long ? 1.15 : 0.30)
        let inputs = [house, alt].map { RenderInput(scene: scene, project: $0, settings: settings) }
        let reel = ClientMovie(
            route: route, inputs: inputs, names: Array(house.looks!.prefix(2).map(\.name)),
            comparison: FinishComparison(a: house, b: alt, scene: scene), captioned: true)
        let url = URL(fileURLWithPath: long ? ".build/Juniper Walkthrough.mp4" : ".build/test-walk.mp4")
        let width = long ? 1600 : 960
        let start = ContinuousClock.now
        try await Task.detached {
            try reel.save(url, device: vision, width: width) { _ in }
        }.value
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        try check(tracks.count == 1 && abs(duration.seconds - reel.duration) < 0.075, "Unexpected video duration")
        let decoder = AVAssetImageGenerator(asset: asset)
        decoder.requestedTimeToleranceBefore = .zero
        decoder.requestedTimeToleranceAfter = .zero
        var before: Data?
        for (i, k) in [0.009, 0.25, 0.505, 0.99].enumerated() {
            let index = Int64(floor(duration.seconds * k * 30))
            let frame = try await decoder.image(at: CMTime(value: index, timescale: 30))
            try check(frame.image.width == width && frame.image.height == width * 9 / 16, "Unexpected movie frame")
            let data = try ProVision.png(frame.image)
            try data.write(to: URL(fileURLWithPath: ".build/film-\(i).png"))
            if i == 0 { before = data }
            if i == 2 { try check(data != before, "Options did not switch") }
        }
        print(
            "Promenade • matched H264 \(width) × \(width*9/16) • \(duration.seconds.display(2)) s at 30 fps • \(start.duration(to:.now).milliseconds.display(0)) ms including verification"
        )
        let old = try Data(contentsOf: url)
        let cancel = Task.detached {
            try reel.save(url, device: vision, width: width) { _ in }
        }
        cancel.cancel()
        do {
            try await cancel.value
            throw CADFailure("Movie ignored cancellation")
        } catch is CancellationError {}
        let current = try Data(contentsOf: url)
        try check(current == old, "Canceled movie overwrote prior output")
        print("Movie decode and atomic cancellation checks passed")
    }
}
