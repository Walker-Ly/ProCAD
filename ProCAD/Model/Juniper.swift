import Foundation
import simd

/// A small coordinated house and garden. The same project feeds the site
/// layout, walk, finish options, schedules, cut drawings and elevations.
extension Project {
    static func juniper() throws -> Project {
        let ground = Level(name: "Ground floor", elevation: 0)
        var p = Project(name: "Juniper House", building: Building(levels: [ground], units: .metric))
        func part(
            _ category: Category, _ name: String, _ x: Double, _ y: Double, _ z: Double, _ w: Double, _ d: Double,
            _ h: Double,
            _ finish: Finish, angle: Double = 0
        ) -> Feature {
            var f = Feature.part(category, level: ground)
            f.name = name
            f.origin = Point3(x, y, z)
            f.size = Point3(w, d, h)
            f.finish = finish
            f.rotation = angle
            return f
        }
        var envelope = [Feature]()
        var interior = [Feature]()
        var trim = [Feature]()
        func opening(_ x: Double, _ w: Double, _ h: Double, _ sill: Double) -> Aperture {
            Aperture(kind: sill == 0 ? .door : .window, start: x, width: w, height: h, sill: sill)
        }
        func wall(
            _ name: String, _ x: Double, _ y: Double, _ length: Double, _ angle: Double, _ openings: [Aperture],
            _ face: Finish
        ) throws {
            var wall = part(.wall, name, x, y, 0, length, 150, 2850, .cream, angle: angle)
            wall.component?.openings = openings
            envelope.append(wall)
            envelope.append(try wall.skin(inside: false, thickness: 24, finish: face))
            trim += try InfillKit(frame: 46).parts(for: wall)
            let u = wall.direction
            let v = Point2(-u.y, u.x)
            for o in openings {
                let center = wall.start + u * (o.start + o.width / 2)
                func frame(
                    _ label: String, _ dx: Double, _ y: Double, _ z: Double, _ width: Double, _ depth: Double,
                    _ height: Double, _ finish: Finish
                ) {
                    let at = center + u * dx + v * y
                    let f = Feature(
                        name: label, operation: .block, size: Point3(width, depth, height),
                        origin: Point3(at.x, at.y, z), rotation: angle, finish: finish)
                    trim.append(f)
                }
                for s: Double in [-1, 1] {
                    frame("Jamb", s * (o.width / 2 - 18), -15, o.sill, 36, 170, o.height, .graphite)
                }
                frame("Head", 0, -15, o.sill + o.height - 42, o.width - 72, 170, 42, .graphite)
                if o.kind == .window {
                    frame("Sill", 0, -26, o.sill, o.width - 72, 192, 45, .graphite)
                    frame("Mullion", 0, -60, o.sill + 45, 34, 56, o.height - 87, .graphite)
                    frame("Window ledge", 0, -152, o.sill - 45, o.width + 110, 106, 45, .teak)
                }
                frame("Exterior reveal", 0, -141, o.sill + o.height + 9, o.width + 155, 84, 65, .cedar)
            }
        }
        try wall(
            "South elevation", 0, -2025, 10000, 0,
            [
                opening(800, 1640, 1660, 615), opening(4260, 1480, 2370, 0), opening(6720, 2460, 1900, 400),
            ], .whiteLap)
        try wall(
            "North elevation", 0, 4425, 10000, 180,
            [
                opening(900, 2310, 1260, 1100), opening(4620, 1180, 2290, 0), opening(7810, 1260, 1360, 850),
            ], .cedar)
        try wall("East elevation", 4925, 1200, 6300, 90, [opening(1610, 2500, 1530, 730)], .cedar)
        try wall("West elevation", -4925, 1200, 6300, -90, [opening(2440, 1630, 1410, 820)], .cedar)
        let shell = Project(features: envelope, building: p.building)
        var ridge = RoofSet(level: ground)
        try ridge.fit(shell)
        ridge.pitch = 5.5
        ridge.overhang = 475
        ridge.thickness = 156
        ridge.infill = .cedar
        try p.addAssembly("Shell & cladding", envelope, level: ground)
        try p.addAssembly("Window surrounds", trim, level: ground)
        try p.addAssembly("Ridge", ridge.parts(), level: ground)
        let deck = part(.deck, "Front terrace", 0, -3100, -40, 10000, 1952, 40, .teak)
        let slab = part(.slab, "Foundation", 0, 1200, -210, 10000, 6600, 193, .concrete)
        let floor = part(.flooring, "White oak", 0, 1200, -17, 10000, 6600, 17, .oakBoards)
        let ceiling = part(.ceiling, "Ceiling", 0, 1200, 2810, 9700, 6300, 40, .cream)
        try p.addAssembly("Slab, floors & ceiling", [slab, floor, ceiling, deck], level: ground)
        var divide = part(.wall, "Bedroom partition", -2090, 1200, 0, 6300, 122, 2810, .cream, angle: 90)
        divide.component?.openings = [opening(660, 950, 2180, 0)]
        interior.append(divide)
        interior.append(part(.baseboard, "North skirting", -1413, 4340, 0, 1100, 19, 116, .cream))
        for x: Double in [-1750, 1750] {
            let post = part(.column, "Porch post", x, -3710, 0, 152, 152, 2460, .cedar)
            interior.append(post)
        }
        interior.append(part(.beam, "Porch beam", 0, -3710, 2460, 3870, 160, 140, .cedar))
        for i in 0...12 {
            interior.append(
                part(.joist, "Cedar awning", Double(i - 6) * 310, -2980, 2600, 1730, 64, 30, .teak, angle: 90))
        }
        try p.addAssembly("Partition & porch", interior, level: ground)
        var cabinets = Casework(level: ground)
        cabinets.width = 3840
        cabinets.height = 880
        cabinets.count = 6
        cabinets.origin = Point3(2480, 4045, 0)
        cabinets.cabinet = .walnut
        cabinets.splash = 135
        try p.add(cabinets)
        func kit(_ kind: FixtureKit.Kind, _ x: Double, _ y: Double, _ yaw: Double = 0) throws {
            var set = FixtureKit(level: ground, kind: kind)
            set.origin = Point2(x, y)
            set.yaw = yaw
            try p.addAssembly(kind.rawValue, set.parts(), level: ground)
        }
        try kit(.sofa, 4260, 764, -90)
        try kit(.dining, 735, 1270, 90)
        for y: Double in [765, 1775] {
            try kit(.chair, -100, y, 90)
            try kit(.chair, 1570, y, -90)
        }
        try kit(.bed, -3480, 3070)
        try kit(.bench, 3450, -2630)
        for (x, y) in [
            (-850, -750), (2700, -745), (-865, 1420), (2530, 1440), (680, 3150), (3330, 3190),
            (-3290, -1020), (-3360, 1610), (-3310, 3690),
        ] {
            p.features.append(
                Feature(
                    name: "Warm recessed light", operation: .cylinder, size: Point3(125, 125, 8),
                    origin: Point3(Double(x), Double(y), 2802), finish: .cream, downlight: 3.2, detailLevel: ground.id))
        }
        var groundworks = [Feature]()
        func plot(
            _ c: Category, _ name: String, _ left: Double, _ right: Double, _ bottom: Double, _ top: Double,
            _ finish: Finish
        ) {
            let h = c.defaults.z
            groundworks.append(
                part(c, name, (left + right) * 0.5, (bottom + top) * 0.5, -h, right - left, top - bottom, h, finish))
        }
        plot(.lawn, "West lawn", -9700, -5000, -8200, 8700, .lawn)
        plot(.lawn, "East lawn", 5000, 9700, -8200, 8700, .lawn)
        plot(.lawn, "Rear garden", -5000, 5000, 4524, 8700, .lawn)
        plot(.paving, "Approach", -900, 900, -8200, -4076, .sandstone)
        for sign: Double in [-1, 1] {
            let a = sign * 900
            let b = sign * 5000
            plot(.bed, "Perennial border", min(a, b), max(a, b), -5160, -4076, .mulch)
            plot(.lawn, "Front lawn", min(a, b), max(a, b), -8200, -5160, .lawn)
            groundworks.append(part(.fence, "Privacy screen", sign * 9510, 240, 0, 16620, 64, 1580, .cedar, angle: 90))
            groundworks.append(part(.hedge, "Laurel", sign * 9060, 480, 0, 15000, 560, 1240, .boxwood, angle: 90))
            var row = PlantingRow(level: ground)
            row.start = Point2(sign * 1400, -4610)
            row.end = Point2(sign * 4530, -4610)
            row.spread = 755
            row.height = 590
            row.spacing = 790
            groundworks += try row.places()
        }
        groundworks.append(part(.fence, "North fence", 0, 8550, 0, 19000, 62, 1580, .cedar))
        try p.addAssembly("Site & borders", groundworks, level: ground)
        var trees = [Feature]()
        for (x, y, r, h) in [
            (-7120, -4150, 3550, 5350), (-6920, 2690, 3310, 5570), (7180, -1640, 3450, 5370), (6880, 4950, 3600, 6320),
            (-3030, 6770, 3180, 4780), (2540, 6700, 3410, 5770),
        ] {
            trees.append(part(.tree, "Olive", Double(x), Double(y), 0, Double(r), Double(r), Double(h), .olive))
        }
        try p.addAssembly("Olive grove", trees, level: ground)
        var book = DrawingBook()
        book.author = "ProCAD Studio"
        book.job = "JH-001"
        book.issue = "Concept review"
        book.roomTags = [
            RoomTag(level: ground.id, position: Point2(-3480, 240), name: "Bedroom"),
            RoomTag(level: ground.id, position: Point2(2400, -915), name: "Living + dining"),
        ]
        p.drawings = book
        p.stations = [
            ViewStation(
                name: "Garden approach", level: ground.id,
                pose: WalkPose(position: Point2(0, -7680), yaw: .pi / 2, pitch: 0.08, fieldOfView: 68)),
            ViewStation(
                name: "Kitchen & living", level: ground.id,
                pose: WalkPose(position: Point2(-1160, -325), yaw: 0.71, pitch: -0.08, fieldOfView: 73)),
            ViewStation(
                name: "East patio", level: ground.id,
                pose: WalkPose(position: Point2(7740, -6340), yaw: 2.34, pitch: 0.035, fieldOfView: 68)),
        ]
        p.looks = [
            Look("Juniper · zinc & oak", project: p),
            Look(
                "Orchard · clay & cedar",
                project: p.styled([
                    .gableRoof: .clay, .cladding: .cedar, .gableEnd: .cedar, .flooring: .parquet, .tree: .maple,
                    .paving: .bluestone, .cabinet: .sage, .deck: .darkBoards,
                ])),
            Look(
                "Coastal · slate & white",
                project: p.styled([
                    .gableRoof: .slate, .cladding: .whiteLap, .gableEnd: .whiteLap, .lawn: .meadow, .cabinet: .cream,
                    .counter: .soapstone,
                ])),
        ]
        try p.validate()
        return p
    }
}
