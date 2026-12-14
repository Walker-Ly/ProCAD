import Foundation

@main
struct LoadBench {
    static func main() throws {
        let level = Level(name: "Story", elevation: 0)
        var model = Project(name: "Large document", building: Building(levels: [level]))
        for i in 0..<4096 {
            var f = Feature.part(.wall, level: level)
            f.id = UInt64(i) + 1
            f.name = "Wall \(i)"
            f.origin = Point3(Double(i % 64) * 4100, Double(i / 64) * 300, 0)
            model.features.append(f)
        }
        let build = ContinuousClock.now
        var scene = try KernelScene.evaluate(model)
        print("4096 walls Swift/C/Rust \(build.duration(to:.now).milliseconds.display()) ms")
        var encode = [Double]()
        var decode = [Double]()
        for _ in 0..<10 {
            let t = ContinuousClock.now
            let data = try Folio.encode(model)
            encode.append(t.duration(to: .now).milliseconds)
            let d = ContinuousClock.now
            let roundtrip = try Folio.decode(data)
            decode.append(d.duration(to: .now).milliseconds)
            try check(roundtrip == model, "Lost document data")
        }
        print("Document encode p50 \(encode.sorted()[5].display()) ms  decode p50 \(decode.sorted()[5].display()) ms")
        var edits = [Double]()
        for i in 0..<125 {
            model.features[i].origin.x += 1
            let t = ContinuousClock.now
            scene = try KernelScene.evaluate(model, prior: scene)
            try check(scene.view.rebuilt == 1, "Incorrect dependency invalidation")
            edits.append(t.duration(to: .now).milliseconds)
        }
        edits.sort()
        print(
            "Single edits p50 \(edits[62].display()) ms  p95 \(edits[118].display()) ms. Kernel arrays \((Double(scene.view.bytes)/1_048_576).display()) MiB."
        )
        let original = Project.bearing
        var features = original
        var latest = try KernelScene.evaluate(original)
        let pressure = ContinuousClock.now
        for i in 0..<5000 {
            features.features[0].size.x = Double(145 + i % 25)
            latest = try KernelScene.evaluate(features, prior: latest)
            try check(latest.view.rebuilt == 1 && latest.bodies[0].volume > 0, "Repeated edit failed")
            if i % 250 == 0 {
                let data = try Folio.encode(features)
                try check((try? Folio.decode(data)) == features, "Checkpoint mismatch")
            }
        }
        print(
            "5000 consecutive assembly edits with 20 checkpoint round trips \(pressure.duration(to:.now).milliseconds.display()) ms"
        )
        let home = try Project.juniper()
        let shell = try KernelScene.evaluate(home)
        let sheets = home.sheets.set(for: home)
        let token = CancelToken()
        var timings = [Double]()
        for _ in 0..<8 {
            let stamp = ContinuousClock.now
            let pdf = try Bluebook.pdf(home, scene: shell, book: home.sheets, pages: sheets, token: token)
            timings.append(stamp.duration(to: .now).milliseconds)
            try check(pdf.count > 20000, "Unexpected empty drawing set")
        }
        print(
            "Juniper \(home.features.count) features, \(sheets.count) sheets  vector PDF p50 \(timings.sorted()[4].display(2)) ms"
        )
        let alternate = home.looks![1].apply(to: home)
        var priceTimes = [Double]()
        let indices = alternate.features.indices.filter { alternate.features[$0].component?.category == .cladding }
        for _ in 0..<100 {
            let stamp = ContinuousClock.now
            let totals = FinishComparison(a: home, b: alternate, scene: shell)
            guard let proposal = SwatchForecast(totals, project: alternate, scene: shell, ids: indices) else {
                throw CADFailure("No forecast available")
            }
            let priced = Finish.library.compactMap { proposal.delta(applying: $0) }
            try check(priced.count == Finish.library.count, "Incomplete demonstration price book")
            priceTimes.append(stamp.duration(to: .now).milliseconds)
        }
        print(
            "Finish totals and \(Finish.library.count) cladding forecasts p50 \(priceTimes.sorted()[50].display(2)) ms")
        let before = ContinuousClock.now
        let route = try ClientRoute(project: home, scene: shell, stations: home.stations!, speed: 1760, pause: 1.15)
        print(
            "Three-stop checked tour, \((route.distance/1000).display(2)) m route in \(before.duration(to:.now).milliseconds.display(2)) ms"
        )
        let ground = try Project.hillside()
        let site = try KernelScene.evaluate(ground)
        let now = ContinuousClock.now
        for _ in 0..<200 {
            let grade = try GradeStudy(site, terrain: ground.features[0], token: token)
            try check(grade.area > 0 && grade.net < 0, "Incorrect site data")
        }
        print("35 stations contour and cut/fill mean \((now.duration(to:.now).milliseconds/200).display(3)) ms")
    }
}
