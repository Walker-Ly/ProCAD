import Foundation

enum SurfacePattern: UInt32, Codable, Sendable, CaseIterable, Identifiable {
    case smooth, oak, walnut, marble, soapstone, oakBoards, darkBoards, subway, porcelain, concrete, terrazzo,
        herringbone
    // 12 is reserved for a document's photographic texture in ProVision.
    case grass = 13
    case mulch, masonry, lap, standingSeam, pavers, foliage, shingle, woven, gravel, glass
    var id: UInt32 { rawValue }
    var name: String {
        switch self {
        case .smooth: "Solid"
        case .oak: "Rift oak"
        case .walnut: "Walnut"
        case .marble: "Marble"
        case .soapstone: "Soapstone"
        case .oakBoards: "Oak planks"
        case .darkBoards: "Walnut planks"
        case .subway: "Subway tile"
        case .porcelain: "Square tile"
        case .concrete: "Concrete"
        case .terrazzo: "Terrazzo"
        case .herringbone: "Herringbone"
        case .grass: "Grass"
        case .mulch: "Bark"
        case .masonry: "Running bond"
        case .lap: "Lap siding"
        case .standingSeam: "Standing seam"
        case .pavers: "Pavers"
        case .foliage: "Foliage"
        case .shingle: "Shingles"
        case .woven: "Fabric"
        case .gravel: "Gravel"
        case .glass: "Glass"
        }
    }
}
extension Finish {
    func patterned(_ pattern: SurfacePattern, _ scale: Double, angle: Double = 0) -> Self {
        var m = self
        m.pattern = pattern
        m.repeatMM = scale
        m.grainAngle = angle
        return m
    }
    func validate() throws {
        try check(
            (1...128).contains(name.count) && (0...1).contains(metal) && (0.02...1).contains(roughness)
                && (0...2).allSatisfy { (0...1).contains(rgb[$0]) }
                && (1...100000).contains(repeatMM ?? 1000) && abs(grainAngle ?? 0) <= 360000, "Invalid material.")
    }
    static let calacatta = Finish("Calacatta", 0xF2EEE8, 0.045, 0.22).patterned(.marble, 2100)
    static let soapstone = Finish("Soapstone", 0x44494F, 0.06, 0.34).patterned(.soapstone, 1800)
    static let travertine = Finish("Warm marble", 0xCFB89D, 0.04, 0.39).patterned(.marble, 1550)
    static let oak = Finish("White oak", 0xCFA779, 0.04, 0.53).patterned(.oak, 2000, angle: 90)
    static let walnut = Finish("Walnut", 0x855035, 0.04, 0.45).patterned(.walnut, 1850, angle: 90)
    static let oakBoards = Finish("Oak planks", 0xCEAD88, 0.04, 0.52).patterned(.oakBoards, 1500)
    static let darkBoards = Finish("Walnut planks", 0x80523D, 0.04, 0.46).patterned(.darkBoards, 1400)
    static let parquet = Finish("Herringbone", 0xBD9364, 0.03, 0.42).patterned(.herringbone, 650, angle: 45)
    static let metro = Finish("Glazed tile", 0xEEEDE8, 0.08, 0.19).patterned(.subway, 225)
    static let subwayGreen = Finish("Sage tile", 0x64837D, 0.07, 0.23).patterned(.subway, 195)
    static let squareTile = Finish("Porcelain tile", 0xB2B4AD, 0.05, 0.45).patterned(.porcelain, 600)
    static let terrazzo = Finish("Terrazzo", 0xD8CEC1, 0.04, 0.37).patterned(.terrazzo, 530)
    static let concrete = Finish("Cast concrete", 0x9A9B96, 0.04, 0.78).patterned(.concrete, 1350)
    static let sage = Finish("Sage", 0x839587, 0.03, 0.43)
    static let ink = Finish("Ink blue", 0x263F59, 0.04, 0.4)
    static let cream = Finish("Linen", 0xE6DDCE, 0.03, 0.41)
    static let seam = Finish("Zinc seam", 0x3C4750, 0.56, 0.44).patterned(.standingSeam, 425)
    static let clay = Finish("Clay shingles", 0xA0563B, 0.015, 0.68).patterned(.shingle, 320)
    static let slate = Finish("Slate roof", 0x495361, 0.015, 0.65).patterned(.shingle, 410)
    static let cedar = Finish("Cedar siding", 0xB47C50, 0.035, 0.55).patterned(.lap, 156)
    static let whiteLap = Finish("Painted lap", 0xE9E8DF, 0.035, 0.62).patterned(.lap, 175)
    static let masonry = Finish("Fired brick", 0x975940, 0.02, 0.82).patterned(.masonry, 240)
    static let teak = Finish("Teak deck", 0xAC784F, 0.03, 0.59).patterned(.oakBoards, 1140)
    static let sandstone = Finish("Sandstone", 0xCFBEA3, 0.02, 0.70).patterned(.pavers, 760)
    static let bluestone = Finish("Bluestone", 0x637482, 0.045, 0.64).patterned(.pavers, 960)
    static let gravel = Finish("Pearl gravel", 0xB1AAA0, 0.04, 0.87).patterned(.gravel, 550)
    static let lawn = Finish("Fescue", 0x658143, 0.018, 0.85).patterned(.grass, 950)
    static let meadow = Finish("Meadow", 0x98A057, 0.018, 0.82).patterned(.grass, 1080)
    static let mulch = Finish("Bark mulch", 0x60422D, 0.019, 0.90).patterned(.mulch, 600)
    static let olive = Finish("Olive", 0x758057, 0.02, 0.74).patterned(.foliage, 58)
    static let boxwood = Finish("Boxwood", 0x405D34, 0.02, 0.72).patterned(.foliage, 36)
    static let maple = Finish("Red maple", 0x9A4529, 0.025, 0.65).patterned(.foliage, 72)
    static let linenFabric = Finish("Flax weave", 0xCEC1AD, 0.015, 0.78).patterned(.woven, 220)
    static let indigo = Finish("Indigo weave", 0x425976, 0.015, 0.80).patterned(.woven, 228)
    static let glass = Finish("Clear glass", 0xF6FDFF, 0.0, 0.05).patterned(.glass, 1000)
    static let tinted = Finish("Smoke glass", 0xA3BFCE, 0.0, 0.06).patterned(.glass, 1000)
    static let outdoors: [Finish] = [
        .seam, .slate, .clay, .cedar, .whiteLap, .masonry, .teak, .sandstone, .bluestone, .gravel, .lawn, .meadow,
        .mulch, .olive, .boxwood, .maple, .glass, .tinted,
    ]
    static let library: [Finish] =
        [
            .calacatta, .soapstone, .travertine, .terrazzo, .oak, .walnut, .oakBoards, .darkBoards,
            .parquet, .metro, .subwayGreen, .squareTile, .concrete, .sage, .ink, .cream, .pearl, .brass, .copper,
            .graphite,
            .alloy, .titanium, .rubber, .cobalt, .linenFabric, .indigo,
        ] + outdoors
    static func sorted(for category: Category?) -> [Finish] {
        guard let category else { return library }
        let preferred: [Finish]
        switch category {
        case .tree, .shrub, .hedge: preferred = [.olive, .boxwood, .maple]
        case .gableRoof, .shedRoof: preferred = [.seam, .slate, .clay, .copper]
        case .cladding, .gableEnd, .fence, .soffit:
            preferred = [.cedar, .whiteLap, .masonry, .plaster, .teak, .graphite]
        case .deck, .paving, .bed, .lawn, .retainingWall:
            preferred = [.lawn, .meadow, .sandstone, .bluestone, .gravel, .teak, .mulch, .concrete]
        case .furniture: preferred = [.linenFabric, .indigo, .walnut, .oak, .cream]
        case .glazing: preferred = [.glass, .tinted]
        case .doorLeaf: preferred = [.oak, .walnut, .teak, .cedar, .cream, .ink]
        default: return library
        }
        return preferred + library.filter { !preferred.contains($0) }
    }
}

/// Stores material and visibility deltas by stable feature identity. Later
/// dimensions, opening edits and newly added features are preserved.
struct Look: Codable, Equatable, Identifiable, Sendable {
    struct Change: Codable, Equatable, Sendable {
        var id: PartID
        var finish: Finish
        var visible: Bool
    }
    var id = UUID()
    var name: String
    var changes: [Change]
    init(_ name: String, project: Project) {
        self.name = name
        changes = project.features.map { Change(id: $0.id, finish: $0.finish, visible: $0.visible) }
    }
    func apply(to project: Project) -> Project {
        var value = project
        let changes = Dictionary(uniqueKeysWithValues: changes.map { ($0.id, $0) })
        for index in value.features.indices {
            guard let patch = changes[value.features[index].id] else { continue }
            value.features[index].finish = patch.finish
            value.features[index].visible = patch.visible
        }
        return value
    }
}

extension Project {
    func styled(_ substitutions: [Category: Finish]) -> Project {
        var value = self
        for (category, finish) in substitutions {
            let affected = features.indices.filter { features[$0].component?.category == category }
            for index in finishTargets(affected) { value.features[index].finish = finish }
        }
        return value
    }
    mutating func capture(_ name: String) throws {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try check(!title.isEmpty && title.count <= 100, "Name this option with 1–100 characters.")
        var all = looks ?? []
        try check(all.count < 24, "A model supports up to 24 options.")
        try check(!all.contains { $0.name.caseInsensitiveCompare(title) == .orderedSame }, "Use a unique option name.")
        all.append(Look(title, project: self))
        looks = all
    }
}
