import CoreGraphics
import Foundation
import ImageIO

/// Material samples clipped to the projected, visible regions. Image
/// patterns are used only on the color presentation. The other styles keep
/// their vector graphics and searchable text completely independent of this.
struct SheetMaterials: Sendable {
    private static func load(_ name: String) -> [CGImage] {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let bitmap = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return [] }
        let w = bitmap.width / 2
        let h = bitmap.height / 2
        return (0..<4).compactMap { j in
            bitmap.cropping(to: CGRect(x: j % 2 * w + 9, y: j / 2 * h + 9, width: w - 18, height: h - 18))
        }
    }
    private static let atlas = load("Surfaces")
    private static let grounds = load("Grounds")
    private let samples: [UUID: CGImage]
    init(project: Project) {
        var images: [UUID: CGImage] = [:]
        for sample in project.samples ?? [] {
            if let source = CGImageSourceCreateWithData(sample.data as CFData, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            {
                images[sample.id] = image
            }
        }
        samples = images
    }
    func image(for finish: Finish) -> CGImage? {
        if let id = finish.sampleID { return samples[id] }
        let j: Int
        switch finish.pattern {
        case .oak, .oakBoards, .herringbone, .lap: j = 0
        case .walnut, .darkBoards: j = 1
        case .marble: j = 2
        case .soapstone: j = 3
        case .grass: return Self.grounds.first
        case .mulch: return Self.grounds.count == 4 ? Self.grounds[1] : nil
        case .gravel: return Self.grounds.count == 4 ? Self.grounds[2] : nil
        case .woven: return Self.grounds.count == 4 ? Self.grounds[3] : nil
        default: return nil
        }
        guard Self.atlas.indices.contains(j) else { return nil }
        return Self.atlas[j]
    }
}
