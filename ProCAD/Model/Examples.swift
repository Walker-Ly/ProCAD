import Foundation

extension Project {
    /// A dimensioned, editable bearing fixture. All geometry is regenerated
    /// through the same operations available in the workspace.
    static var bearing: Project {
        let base = Assembly(name: "Base plate")
        let hub = Assembly(name: "Bearing housing")
        let fasteners = Assembly(name: "Fasteners")
        var parts: [Feature] = []
        func plate(
            _ name: String, _ width: Double, _ depth: Double, _ height: Double, _ z: Double, _ r: Double,
            _ finish: Finish
        ) {
            parts.append(
                Feature(
                    name: name, operation: .fillet, size: Point3(width, depth, height),
                    origin: Point3(0, 0, z), parameter: r, group: base.id, finish: finish))
        }
        func turn(
            _ name: String, _ outline: [Point2], _ finish: Finish, at center: Point3 = .zero, group: PartID? = nil
        ) {
            parts.append(
                Feature(
                    name: name, operation: .revolve, origin: center, profile: outline,
                    group: group ?? hub.id, finish: finish))
        }
        plate("Mounting plate", 144, 106, 12, 0, 13, .titanium)
        plate("Isolation pad", 137, 99, 3, -3, 10, .rubber)
        turn(
            "Flanged hub",
            [
                Point2(20, 12), Point2(43, 12), Point2(44, 13), Point2(44, 20), Point2(42, 22),
                Point2(36, 22), Point2(32, 26), Point2(32, 43), Point2(30, 45), Point2(20, 45),
            ], .cobalt)
        turn(
            "Outer race",
            [
                Point2(16, 15), Point2(20, 15), Point2(20, 45), Point2(26, 45),
                Point2(26, 48), Point2(25, 49), Point2(17, 49), Point2(16, 48),
            ], .alloy)
        turn(
            "Bronze bushing",
            [
                Point2(11, 18), Point2(16, 18), Point2(16, 49), Point2(17.5, 49),
                Point2(17.5, 53), Point2(16.5, 54), Point2(12, 54), Point2(11, 53),
            ], .brass)
        turn("Seal", [Point2(32, 33), Point2(32.8, 33), Point2(32.8, 36), Point2(32, 36)], .graphite)
        let locations = [(-56.0, -37.0), (56, -37), (56, 37), (-56, 37)]
        for (i, xy) in locations.enumerated() {
            let p = Point3(xy.0, xy.1, 12)
            turn(
                "Washer \(i+1)", [Point2(3.5, 0), Point2(9, 0), Point2(9, 1.5), Point2(3.5, 1.5)], .alloy, at: p,
                group: fasteners.id)
            turn(
                "Socket cap \(i+1)",
                [
                    Point2(0, 1.5), Point2(6.5, 1.5), Point2(6.5, 7),
                    Point2(5.5, 8), Point2(3, 8), Point2(3, 4), Point2(0, 4),
                ], .graphite, at: p, group: fasteners.id)
        }
        return Project(name: "Bearing fixture", groups: [base, hub, fasteners], features: parts)
    }
}

extension Project {
    /// Open-roof study, with every opening cut by ProCore. Sizes describe
    /// model geometry only. Members are not a specified structural system.
    static var courtyard: Project {
        let ground = Level(name: "Ground", elevation: 0)
        let canopy = Level(name: "Canopy", elevation: 2800)
        let exterior = Assembly(name: "Exterior walls")
        let interior = Assembly(name: "Partitions")
        let foundation = Assembly(name: "Foundation")
        let deck = Assembly(name: "Terrace framing")
        var p = Project(
            name: "Courtyard studio", groups: [foundation, exterior, interior, deck],
            building: Building(levels: [ground, canopy], units: .metric))
        func door(_ start: Double, _ width: Double = 1000) -> Aperture {
            Aperture(kind: .door, start: start, width: width, height: 2200, sill: 0)
        }
        func window(_ start: Double, _ width: Double) -> Aperture {
            Aperture(kind: .window, start: start, width: width, height: 1600, sill: 700)
        }
        func wall(_ name: String, _ a: Point2, _ b: Point2, _ openings: [Aperture], inside: Bool = false) {
            var f = Feature.part(.wall, level: ground)
            f.name = name
            f.anchor(a, b)
            f.size.y = inside ? 100 : 180
            f.size.z = 2800
            f.group = inside ? interior.id : exterior.id
            f.finish = inside ? .plaster : .pearl
            f.component?.openings = openings
            p.put(f)
        }
        var slab = Feature.part(.slab, level: ground)
        slab.group = foundation.id
        slab.name = "Main slab"
        slab.size = Point3(10600, 7200, 200)
        slab.origin.z = -200
        slab.finish = Finish("Honed concrete", 0x97999B, 0.08, 0.66)
        p.put(slab)
        var terrace = Feature.part(.slab, level: ground)
        terrace.group = foundation.id
        terrace.name = "Terrace slab"
        terrace.size = Point3(6400, 2300, 160)
        terrace.origin = Point3(1900, -4750, -210)
        p.put(terrace)
        wall("Front", Point2(-5100, -3370), Point2(5100, -3370), [window(600, 2100), door(3600), door(5600, 3700)])
        wall(
            "Rear", Point2(-5100, 3370), Point2(5100, 3370),
            [window(550, 2000), window(3700, 1950), window(7200, 2100)])
        wall("West", Point2(-5010, -3280), Point2(-5010, 3280), [window(950, 1200), window(3900, 1800)])
        wall("East", Point2(5010, -3280), Point2(5010, 3280), [window(550, 2000), window(3200, 2550)])
        wall("Hall", Point2(-1650, -3280), Point2(-1650, 3280), [door(800, 900), door(3950, 900)], inside: true)
        wall("Suite", Point2(-4920, 0), Point2(-1700, 0), [], inside: true)
        wall("Utility", Point2(-1600, 900), Point2(1220, 900), [door(1000, 900)], inside: true)
        wall("Kitchen", Point2(1170, 950), Point2(1170, 3280), [], inside: true)
        for x in [-1000.0, 4700] {
            var post = Feature.part(.column, level: ground)
            post.group = deck.id
            post.origin = Point3(x, -5590, -50)
            post.size = Point3(160, 160, 2850)
            post.name = x < 0 ? "West post" : "East post"
            p.put(post)
        }
        var beam = Feature.part(.girder, level: canopy)
        beam.name = "Terrace girder"
        beam.group = deck.id
        beam.origin = Point3(1850, -5590, 2800)
        beam.size = Point3(6160, 170, 250)
        p.put(beam)
        var ledger = Feature.part(.beam, level: canopy)
        ledger.name = "Ledger"
        ledger.group = deck.id
        ledger.origin = Point3(1850, -3370, 2800)
        ledger.size = Point3(6160, 170, 250)
        p.put(ledger)
        for i in 0..<10 {
            var f = Feature.part(.joist, level: canopy)
            f.group = deck.id
            f.name = "Trellis \(i+1)"
            f.origin = Point3(-1030 + Double(i) * 640, -4460, 3050)
            f.rotation = 90
            f.size = Point3(2830, 85, 150)
            p.put(f)
        }
        return p
    }
}
