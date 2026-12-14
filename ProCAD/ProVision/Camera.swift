import Foundation
import simd

enum Angle: String, CaseIterable, Identifiable, Sendable {
    case iso = "Isometric"
    case top = "Top"
    case front = "Front"
    case right = "Right"
    case back = "Back"
    case left = "Left"
    case bottom = "Bottom"
    var id: String { rawValue }
    var orientation: (Double, Double) {
        switch self {
        case .iso: (-0.98, 0.585)
        case .top: (-.pi / 2, .pi / 2)
        case .front: (-.pi / 2, 0)
        case .right: (0, 0)
        case .back: (.pi / 2, 0)
        case .left: (.pi, 0)
        case .bottom: (-.pi / 2, -.pi / 2)
        }
    }
}
enum RenderStyle: String, CaseIterable, Identifiable, Sendable {
    case studio = "Studio"
    case photograph = "Photoreal"
    case edged = "Shaded edges"
    case wire = "Wireframe"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .studio: "circle.lefthalf.filled"
        case .photograph: "camera.aperture"
        case .edged: "cube.fill"
        case .wire: "cube"
        }
    }
}
enum Backdrop: String, CaseIterable, Identifiable, Sendable {
    case midnight = "Midnight"
    case paper = "Paper"
    case slate = "Slate"
    case garden = "Garden"
    var id: String { rawValue }
}

struct Extents: Equatable, Sendable {
    var lo: Point3
    var hi: Point3
    var center: Point3 { (lo + hi) * 0.5 }
    var span: Point3 { hi - lo }
    var radius: Double { max(0.00001, simd_length(span) * 0.5) }

    init(lo: Point3, hi: Point3) {
        self.lo = lo
        self.hi = hi
    }
    init(scene: KernelScene?, project: Project, only id: PartID? = nil) {
        var low = Point3(repeating: .infinity)
        var high = -low
        if let scene {
            for f in project.features where (id == nil && f.visible) || id == f.id {
                guard let b = scene.body(f.id) else { continue }
                low = simd_min(low, b.minPoint.value)
                high = simd_max(high, b.maxPoint.value)
            }
        }
        self = low.x.isFinite ? Extents(lo: low, hi: high) : Extents(lo: Point3(-50, -50, 0), hi: Point3(50, 50, 50))
    }
    func corners(_ visit: (Point3) -> Void) {
        for i in 0..<8 { visit(Point3(i & 1 == 0 ? lo.x : hi.x, i & 2 == 0 ? lo.y : hi.y, i & 4 == 0 ? lo.z : hi.z)) }
    }
}

struct Camera: Equatable, Sendable {
    var target = Point3.zero
    var azimuth = Angle.iso.orientation.0
    var elevation = Angle.iso.orientation.1
    var span = 180.0
    var perspective = false
    var walkDistance: Double?
    var distance: Double { walkDistance ?? span * 1.9 }
    var right: Point3 { Point3(-sin(azimuth), cos(azimuth), 0) }
    var outward: Point3 { Point3(cos(azimuth) * cos(elevation), sin(azimuth) * cos(elevation), sin(elevation)) }
    var up: Point3 { simd_cross(outward, right) }

    mutating func look(_ angle: Angle) { (azimuth, elevation) = angle.orientation }
    mutating func orbit(dx: Double, dy: Double) {
        azimuth = (azimuth - dx * 0.007).truncatingRemainder(dividingBy: 2 * .pi)
        elevation = max(-.pi / 2, min(.pi / 2, elevation + dy * 0.007))
    }
    mutating func pan(dx: Double, dy: Double, height: Double) {
        target -= (right * dx - up * dy) * (span / max(1, height))
    }
    mutating func zoom(factor: Double, anchor: CGPoint, size: CGSize) {
        guard factor.isFinite && factor > 0, size.height > 0 else { return }
        let old = span
        span = min(6e9, max(1e-5, span * factor))
        let offset = right * (anchor.x - size.width / 2) + up * (size.height / 2 - anchor.y)
        target += offset * ((old - span) / size.height)
    }
    mutating func fit(_ bounds: Extents, aspect: Double) {
        target = bounds.center
        var half = 0.0
        let ratio = max(0.05, aspect)
        let x = right
        let y = up
        let n = outward
        let pivot = target
        let perspective = self.perspective
        bounds.corners { p in
            let v = p - pivot
            let projected = max(abs(simd_dot(x, v)) / ratio, abs(simd_dot(y, v)))
            let depth = perspective ? simd_dot(n, v) / 3.8 : 0
            half = max(half, projected * 1.19 + depth)
        }
        span = max(0.00001, half * 2)
    }
    func depthRange(_ bounds: Extents) -> Double {
        max(span, simd_distance(target, bounds.center) + bounds.radius) * 1.15
    }
    func ray(at point: CGPoint, size: CGSize, bounds: Extents) -> (Point3, Point3) {
        let delta =
            (right * (point.x - size.width / 2) + up * (size.height / 2 - point.y)) * (span / max(1, size.height))
        if perspective { return (target + outward * distance, simd_normalize(delta - outward * distance)) }
        return (target + delta + outward * depthRange(bounds), -outward)
    }
    func project(_ p: Point3, size: CGSize) -> CGPoint? {
        let d = p - target
        let w = perspective ? 1 - simd_dot(d, outward) / distance : 1
        guard w > 0 else { return nil }
        let k = size.height / (span * w)
        return CGPoint(x: size.width / 2 + simd_dot(d, right) * k, y: size.height / 2 - simd_dot(d, up) * k)
    }
    func gridStep(height: Double) -> Double {
        let desired = span * 62 / max(height, 1)
        let base = pow(10, floor(log10(desired)))
        return [1.0, 2, 5, 10].map { $0 * base }.min { abs($0 - desired) < abs($1 - desired) } ?? base
    }
}

struct ViewSettings: Equatable, Sendable {
    var camera = Camera()
    var style: RenderStyle = .studio
    var grid = true
    var shadows = true
    var backdrop: Backdrop = .midnight
    var section: Double?
    var exposure = 1.0
    var mood = LightMood.daylight
    var sunRotation = 0.0
    var room: RoomPreview?
}

extension ViewSettings {
    static func exterior(bounds: Extents, aspect: Double) -> ViewSettings {
        var s = ViewSettings()
        s.grid = false
        s.style = .photograph
        s.camera.perspective = true
        s.camera.azimuth = -1.02
        s.camera.elevation = 0.161
        s.camera.target = bounds.center - Point3(0, 0, bounds.span.z * 0.092)
        s.camera.span = max(1, bounds.span.z * 1.35, (bounds.span.x * 0.84 + bounds.span.y * 0.31) / max(0.45, aspect))
        s.exposure = 1.08
        s.sunRotation = 54
        s.backdrop = .garden
        return s
    }
    static func presentation(bounds: Extents, aspect: Double) -> ViewSettings {
        var s = ViewSettings()
        s.camera.perspective = true
        s.camera.azimuth = -1.24
        s.camera.elevation = 0.29
        s.camera.target = bounds.center + Point3(0, 0.135 * bounds.span.y, -0.055 * bounds.span.z)
        s.camera.span = max(bounds.span.z * 1.56, bounds.span.x * 1.08 / max(0.3, aspect), bounds.span.y * 0.85)
        s.grid = false
        s.style = .photograph
        s.exposure = 1.10
        s.backdrop = .paper
        return s
    }
}

extension Camera {
    static func walking(_ pose: WalkPose, level: Level) -> Camera {
        let distance = 1000.0
        let height = 2 * distance * tan(pose.fieldOfView * .pi / 360)
        var c = Camera(
            azimuth: pose.yaw + .pi, elevation: -pose.pitch, span: height, perspective: true, walkDistance: distance)
        c.target = pose.eye(on: level) - c.outward * distance
        return c
    }
}

enum LightMood: String, CaseIterable, Identifiable, Sendable {
    case daylight = "Daylight"
    case late = "Late sun"
    case overcast = "Overcast"
    var id: String { rawValue }
    var sunDirection: SIMD3<Float> {
        switch self {
        case .daylight: simd_normalize(SIMD3(-0.98, -0.16, 0.41))
        case .late: simd_normalize(SIMD3(-0.94, -0.38, 0.22))
        case .overcast: simd_normalize(SIMD3(-0.33, -0.54, 0.84))
        }
    }
    /// Linear-light color with the apparent light-source radius in radians.
    var sunlight: SIMD4<Float> {
        switch self {
        case .daylight: SIMD4(4.5, 4.24, 3.95, 0.036)
        case .late: SIMD4(4.45, 2.61, 1.26, 0.036)
        case .overcast: SIMD4(0.69, 0.73, 0.78, 0.22)
        }
    }
    var sky: SIMD4<Float> {
        switch self {
        case .daylight: SIMD4(0.98, 1.06, 1.18, 1)
        case .late: SIMD4(0.69, 0.71, 0.84, 1.28)
        case .overcast: SIMD4(1.28, 1.37, 1.48, 0.96)
        }
    }
}

/// These planes supply presentation context only. They are deliberately
/// absent from ProCore, the pick hierarchy, CAD exchange and quantity data.
struct RoomPreview: Equatable, Sendable {
    var low: Point2
    var high: Point2
    var floor: Double
    var ceiling: Double?
    var previewFloor: Bool
    init(plan: WalkPlan, canopy: Bool) {
        low = plan.lo
        high = plan.hi
        floor = plan.level.elevation
        ceiling = canopy ? plan.ceiling : nil
        previewFloor = !plan.hasFloor
    }
}
