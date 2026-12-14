import Foundation

/// The template records a preferred starting workspace. Every new document
/// gets fresh levels, assemblies and feature IDs, with no shared mutable model.
enum ProjectTemplate: String, Codable, CaseIterable, Identifiable, Sendable {
    case blueprint, interior, exterior, landscape, mechanical
    var id: Self { self }
    var title: String {
        switch self {
        case .blueprint: "Blank Blueprint"
        case .interior: "Interior"
        case .exterior: "Exterior"
        case .landscape: "Landscape"
        case .mechanical: "Mechanical Design"
        }
    }
    var detail: String {
        switch self {
        case .blueprint:
            "Draw a floor plan from scratch. See walls, doors, furniture and planting update in 3D as you work."
        case .interior: "Plan rooms, arrange furniture and cabinetry, and compare materials and costs."
        case .exterior: "Shape the building envelope with walls, windows, doors, cladding and pitched roofs."
        case .landscape: "Design planting beds and paths, edit site elevations and review cut and fill."
        case .mechanical: "Sketch and constrain profiles, build solid parts and inspect dimensions in millimeters."
        }
    }
    var starterDescription: String? {
        switch self {
        case .blueprint: nil
        case .interior: "Include an open room with oak flooring and a window"
        case .exterior: "Include a house shell with a gable roof, entry and windows"
        case .landscape: "Include a flat, editable site with 25 elevation points"
        case .mechanical: "Include a rounded 100 × 60 × 12 mm plate"
        }
    }
    var defaultName: String {
        switch self {
        case .blueprint: "Untitled blueprint"
        case .interior: "Untitled interior"
        case .exterior: "Untitled exterior"
        case .landscape: "Untitled landscape"
        case .mechanical: "Untitled part"
        }
    }

    func makeProject(name: String = "", units: DrawingUnits = .projectDefault, includeStarter: Bool = true) throws -> Project {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try check(
            trimmed.count <= 256 && !trimmed.contains(where: \.isNewline),
            "Use a single line of up to 256 characters for the project name.")
        var project = self == .blueprint ? Project.blueprint() : Project()
        project.name = trimmed.isEmpty ? defaultName : trimmed
        project.template = self
        let level = Level(name: self == .landscape ? "Site" : "Ground floor", elevation: 0)
        if self != .mechanical {
            if project.building == nil { project.building = Building(levels: [level]) }
            project.building?.units = units
        }
        if includeStarter {
            switch self {
            case .blueprint: break
            case .interior:
                // An open front and right side keep the room accessible in perspective.
                var floor = Feature.part(.flooring, level: level)
                floor.name = "Oak floor"
                floor.size = Point3(5400, 4200, 16)
                floor.origin.z = -16
                project.put(floor)
                var back = Feature.part(.wall, level: level)
                back.anchor(Point2(2700, 2175), Point2(-2850, 2175))
                back.finish = .cream
                project.put(back)
                var side = Feature.part(.wall, level: level)
                side.anchor(Point2(-2775, 2100), Point2(-2775, -2100))
                project.put(side)
                _ = try project.placeOpening(
                    .window, inWall: side.id, at: Point2(-2775, 0), width: 2100, height: 1550, sill: 750, hinge: true,
                    angle: 0)
            case .exterior:
                let front = try project.placeRoom(
                    from: Point2(-4200, -3000), to: Point2(4200, 3000), level: level,
                    thickness: 150, height: 2850, finish: .whiteLap, floor: true)
                _ = try project.placeOpening(
                    .door, inWall: front.id, at: Point2(0, -2925), width: 1050, height: 2250,
                    sill: 0, hinge: true, angle: 0)
                for x: Double in [-2450, 2450] {
                    _ = try project.placeOpening(
                        .window, inWall: front.id, at: Point2(x, -2925), width: 1850, height: 1550,
                        sill: 725, hinge: true, angle: 0)
                }
                var roof = RoofSet(level: level)
                try roof.fit(project)
                try project.addAssembly("Gable roof", roof.parts(), level: level)
            case .landscape:
                var site = Feature.part(.terrain, level: level)
                site.name = "Site grade"
                site.size = Point3(18000, 12000, 1000)
                project.put(site)
            case .mechanical:
                project.features = [
                    Feature(
                        name: "Base plate", operation: .fillet, size: Point3(100, 60, 12), parameter: 6,
                        finish: .titanium)
                ]
            }
        }
        try project.validate()
        return project
    }
}
