import Foundation
import simd

/// Cabinet construction dimensions are editable inputs, not a fabrication
/// specification. Panels are square-edged stock without joinery allowances.
struct Casework: Sendable {
    enum Style: String, CaseIterable, Sendable {
        case slab = "Slab"
        case shaker = "Frame & panel"
    }
    var name = "Base cabinets"
    var level: Level
    var origin = Point3.zero
    var width = 2400.0
    var depth = 610.0
    var height = 870.0
    var count = 4
    var yaw = 0.0
    var style: Style = .shaker
    var gauge = 18.0
    var toe = 100.0
    var worktop = 30.0
    var overhang = 25.0
    var splash = 0.0
    var cornice = false
    var cabinet: Finish = .oak
    var counter: Finish = .calacatta
    var hardware: Finish = .brass

    func assemble() throws -> (Assembly, [Feature]) {
        try check((1...40).contains(count) && !name.isEmpty && name.count <= 90, "Use a cabinet name and 1–40 modules.")
        let bay = width / Double(count)
        try check(
            (220...2000).contains(bay) && (200...1500).contains(depth) && (8...40).contains(gauge)
                && (0...400).contains(toe) && (320...3500).contains(height - toe),
            "Check the bay width, depth, panel thickness and height. Each bay must be 220–2,000 mm wide.")
        try check(
            (0...180).contains(worktop) && (0...500).contains(overhang) && (0...2000).contains(splash)
                && (worktop > 0 || splash == 0), "Confirm worktop, overhang and backsplash dimensions.")
        let assembly = Assembly(name: name)
        var parts: [Feature] = []
        let angle = yaw * .pi / 180
        let xAxis = Point3(cos(angle), sin(angle), 0)
        let yAxis = Point3(-sin(angle), cos(angle), 0)
        func add(
            _ role: Category, _ label: String, _ w: Double, _ d: Double, _ h: Double, _ x: Double, _ y: Double,
            _ z: Double, _ finish: Finish
        ) {
            var part = Feature.part(role, level: level)
            part.name = label
            part.group = assembly.id
            part.size = Point3(w, d, h)
            part.origin = origin + xAxis * x + yAxis * y + Point3(0, 0, z)
            part.rotation = yaw
            part.finish = finish
            parts.append(part)
        }
        let t = gauge
        let opening = height - toe
        let front = -depth / 2
        let boxDepth = depth - t - 4
        let boxY = (depth - boxDepth) / 2
        if toe > 0 {
            add(.baseboard, "Recessed toe kick", width - 50, depth - 95, toe, 0, 27, 0, .graphite)
        }
        for i in 0..<count {
            let x = -width / 2 + (Double(i) + 0.5) * bay
            let tag = String(i + 1)
            let inner = bay - 2 * t
            let bodyDepth = boxDepth - t
            add(.cabinet, "Left gable " + tag, t, boxDepth, opening, x - (bay - t) / 2, boxY, toe, cabinet)
            add(.cabinet, "Right gable " + tag, t, boxDepth, opening, x + (bay - t) / 2, boxY, toe, cabinet)
            add(.cabinet, "Back " + tag, inner, t, opening, x, (depth - t) / 2, toe, cabinet)
            add(.cabinet, "Bottom " + tag, inner, bodyDepth, t, x, boxY - t / 2, toe, cabinet)
            add(.cabinet, "Top " + tag, inner, bodyDepth, t, x, boxY - t / 2, height - t, cabinet)
            add(
                .cabinet, "Shelf " + tag, inner, bodyDepth - 10, t, x, boxY - t / 2 + 5, toe + (opening - t) / 2,
                cabinet)
            let doors = bay >= 700 ? 2 : 1
            for j in 0..<doors {
                let dw = bay / Double(doors) - 4
                let dh = opening - 5
                let cx = x + (Double(j) - Double(doors - 1) / 2) * (dw + 4)
                let label = tag + (doors == 2 ? (j == 0 ? "L" : "R") : "")
                let bottom = toe + 2.5
                let rail = min(62, dw * 0.21)
                if style == .shaker {
                    for side in [-1.0, 1.0] {
                        add(
                            .cabinet, (side < 0 ? "Left stile " : "Right stile ") + label, rail, t, dh,
                            cx + side * (dw - rail) / 2, front + t / 2, bottom, cabinet)
                    }
                    add(.cabinet, "Lower rail " + label, dw - 2 * rail, t, rail, cx, front + t / 2, bottom, cabinet)
                    add(
                        .cabinet, "Upper rail " + label, dw - 2 * rail, t, rail, cx, front + t / 2, bottom + dh - rail,
                        cabinet)
                    add(
                        .cabinet, "Recessed panel " + label, dw - 2 * rail, t * 0.55, dh - 2 * rail, cx,
                        front + t * 0.725, bottom + rail, cabinet)
                } else {
                    add(.cabinet, "Door " + label, dw, t, dh, cx, front + t / 2, bottom, cabinet)
                }
                let hand = doors == 2 ? (j == 0 ? 1.0 : -1.0) : (i.isMultiple(of: 2) ? 1.0 : -1.0)
                let pullX = cx + hand * (dw - rail) / 2
                let pullZ = toe > 0 ? height - 235 : bottom + 56
                add(.hardware, "Pull " + label, 12, 14, 170, pullX, front - 32, pullZ, hardware)
                for delta in [14.0, 144.0] {
                    add(.hardware, "Pull mount " + label, 11, 25, 12, pullX, front - 12.5, pullZ + delta, hardware)
                }
            }
        }
        if worktop > 0 {
            add(
                .counter, "Countertop", width + 2 * overhang, depth + overhang, worktop, 0, -overhang / 2, height,
                counter)
        }
        if splash > 0 {
            add(.backsplash, "Backsplash", width, 14, splash, 0, depth / 2 - 7, height + worktop, .metro)
        }
        if cornice { add(.crown, "Crown molding", width + 50, 85, 110, 0, front + 14, height, .cream) }
        return (assembly, parts)
    }
}

extension Project {
    mutating func add(_ run: Casework) throws {
        let (group, parts) = try run.assemble()
        if building == nil { building = Building(levels: [run.level]) }
        groups.append(group)
        features.append(contentsOf: parts)
        try validate()
    }
    static func showroom() throws -> Project {
        let ground = Level(name: "Kitchen", elevation: 0)
        let room = Assembly(name: "Room finishes")
        let details = Assembly(name: "Fixtures")
        var project = Project(name: "Studio kitchen", groups: [room], building: Building(levels: [ground], units: .metric))
        func component(_ c: Category, _ name: String, _ size: Point3, _ p: Point3, _ finish: Finish, yaw: Double = 0)
            -> Feature
        {
            var f = Feature.part(c, level: ground)
            f.name = name
            f.size = size
            f.origin = p
            f.finish = finish
            f.rotation = yaw
            f.group = room.id
            return f
        }
        project.put(component(.flooring, "Wide plank floor", Point3(6200, 4700, 18), Point3(0, -850, -18), .oakBoards))
        project.put(component(.wall, "North wall", Point3(6200, 100, 2860), Point3(0, 1450, 0), .cream))
        var west = component(.wall, "Daylight wall", Point3(4200, 100, 2860), Point3(-3050, -700, 0), .cream, yaw: 90)
        west.component?.openings = [Aperture(kind: .window, start: 400, width: 2350, height: 1700, sill: 750)]
        project.put(west)
        project.put(component(.crown, "Perimeter crown", Point3(6100, 110, 140), Point3(50, 1345, 2720), .pearl))
        project.put(component(.crown, "Side crown", Point3(4090, 110, 140), Point3(-2945, -755, 2720), .pearl, yaw: 90))
        project.put(component(.baseboard, "Skirting", Point3(3550, 18, 115), Point3(-2991, -1035, 0), .cream, yaw: 90))
        var base = Casework(name: "Kitchen base", level: ground)
        base.origin = Point3(0, 1095, 0)
        base.width = 4480
        base.count = 8
        base.splash = 660
        base.cabinet = .walnut
        try project.add(base)
        var upper = Casework(name: "Upper cabinets", level: ground)
        upper.origin = Point3(0, 1220, 1560)
        upper.width = 4480
        upper.depth = 360
        upper.height = 950
        upper.count = 8
        upper.toe = 0
        upper.worktop = 0
        upper.cornice = true
        upper.cabinet = .cream
        try project.add(upper)
        var island = Casework(name: "Island", level: ground)
        island.origin = Point3(0, -780, 0)
        island.width = 2440
        island.depth = 900
        island.count = 4
        island.style = .slab
        island.cabinet = .ink
        island.worktop = 55
        island.overhang = 44
        try project.add(island)
        for side in [-1.0, 1.0] {
            var panel = component(
                .counter, "Waterfall end", Point3(44, 944, 870), Point3(side * 1242, -802, 0), .calacatta)
            panel.group = project.groups.last?.id
            project.put(panel)
        }
        project.groups.append(details)
        func fixture(
            _ name: String, _ op: Operation, _ size: Point3, _ center: Point3, _ finish: Finish, _ parameter: Double = 0
        ) {
            project.features.append(
                Feature(
                    name: name, operation: op, size: size, origin: center, parameter: parameter, group: details.id,
                    finish: finish))
        }
        fixture("Induction surface", .fillet, Point3(860, 480, 9), Point3(640, 1075, 900), .rubber, 26)
        for x in [438.0, 850] {
            for y in [966.0, 1183] {
                fixture("Cooking zone", .cylinder, Point3(94, 94, 0.65), Point3(x, y, 909), .titanium, 90)
            }
        }
        fixture("Tall pantry", .fillet, Point3(705, 640, 2340), Point3(-2640, 1078, 0), .graphite, 20)
        for i in 0...1 {
            fixture(
                "Pantry front", .fillet, Point3(343, 60, 2280), Point3(-2640 + (i == 0 ? -174 : 174), 728, 40),
                .titanium, 9)
            fixture(
                "Pantry pull", .block, Point3(16, 38, 610), Point3(-2640 + (i == 0 ? -40 : 40), 679, 875), .graphite)
        }
        for x in [-780.0, 0, 780] {
            let y = -790.0
            fixture("Pendant stem", .cylinder, Point3(7, 7, 790), Point3(x, y, 2070), .brass)
            let shape = [
                Point2(0, 220), Point2(55, 220), Point2(55, 170), Point2(193, 0), Point2(184, 0), Point2(45, 165),
                Point2(0, 165),
            ]
            project.features.append(
                Feature(
                    name: "Pendant shade", operation: .revolve, origin: Point3(x, y, 1850),
                    profile: shape, group: details.id, finish: .graphite))
            fixture("Brass rim", .cylinder, Point3(193, 193, 12), Point3(x, y, 1838), .brass, 184)
        }
        // Explicit geometry for the sample's luminaires and window reveals.
        // The same underside lighting is available on user-created solids.
        for x in [-780.0, 0, 780] {
            fixture("Pendant diffuser", .cylinder, Point3(153, 153, 10), Point3(x, -790, 1868), .pearl)
            project.features[project.features.count - 1].downlight = 0.65
        }
        fixture("Under-cabinet lighting", .block, Point3(4280, 28, 12), Point3(0, 1190, 1548), .pearl)
        project.features[project.features.count - 1].downlight = 3.25
        for z in [750.0, 2402] {
            fixture("Window rail", .block, Point3(64, 2350, 48), Point3(-3031, -1225, z), .cream)
        }
        for y in [-2376.0, -1225, -74] {
            fixture("Window stile", .block, Point3(64, 48, 1604), Point3(-3031, y, 798), .cream)
        }
        fixture("Window sill", .block, Point3(94, 2460, 32), Point3(-2953, -1225, 718), .oak)
        let objects = Assembly(name: "Counter styling")
        project.groups.append(objects)
        func pottery(_ name: String, _ p: Point3, _ outline: [Point2], _ finish: Finish) {
            project.features.append(
                Feature(name: name, operation: .revolve, origin: p, profile: outline, group: objects.id, finish: finish)
            )
        }
        let bowl = [
            Point2(0, 0), Point2(76, 0), Point2(78, 8), Point2(105, 18), Point2(137, 36), Point2(163, 61),
            Point2(183, 93), Point2(181, 98), Point2(176, 98), Point2(156, 66), Point2(131, 42), Point2(100, 26),
            Point2(70, 17), Point2(0, 17),
        ]
        pottery("Serving bowl", Point3(-595, -764, 925), bowl, .walnut)
        let rind = [
            Finish("Mandarin", 0xE18220, 0, 0.56), Finish("Citrus", 0xEEAA29, 0, 0.51),
            Finish("Lime", 0x899537, 0, 0.58),
        ]
        for i in 0..<8 {
            let phi = i == 7 ? Double.pi / 6 : Double(i) * Double.pi / 3
            let radius = i == 7 ? 43.0 : 40.5
            var line = (0...16).map { j -> Point2 in
                let theta = Double(j) * Double.pi / 16
                return Point2(radius * sin(theta), radius * (1 - cos(theta)) * 0.91)
            }
            line[16].x = 0
            let offset = i == 7 ? 52.0 : (i == 6 ? 0.0 : 90.0)
            let base = i == 7 ? 1010.0 : (i == 6 ? 942.0 : 953.0)
            pottery("Citrus", Point3(-595 + offset * cos(phi), -764 + offset * sin(phi), base), line, rind[i % 3])
        }
        for (i, x) in [-1870.0, -1680.0].enumerated() {
            let h = i == 0 ? 275.0 : 195.0
            pottery(
                "Stoneware jar", Point3(x, 1200, 900),
                [Point2(0, 0), Point2(70, 0), Point2(77, 6), Point2(77, h - 18), Point2(72, h - 8), Point2(0, h - 8)],
                .cream)
            pottery(
                "Oak lid", Point3(x, 1200, 900 + h - 8),
                [Point2(0, 0), Point2(76, 0), Point2(76, 15), Point2(73, 19), Point2(0, 19)], .oak)
        }
        try project.capture("Warm walnut")
        let light = project.styled([
            .cabinet: .oak, .counter: .soapstone, .backsplash: .subwayGreen, .flooring: .squareTile, .crown: .cream,
            .hardware: .graphite,
        ])
        let dark = project.styled([
            .cabinet: .ink, .counter: .travertine, .backsplash: .calacatta, .flooring: .parquet, .hardware: .brass,
            .crown: .ink,
        ])
        project.looks?.append(Look("Oak & sage", project: light))
        project.looks?.append(Look("Midnight blue", project: dark))
        return project
    }
}
