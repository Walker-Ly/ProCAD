import Foundation
import simd

/// Presentation-only botany. A design plant's envelope remains the sole
/// definition for measurement, editing, clash reporting, picking and export.
/// Shared unit trees are transformed at each planting position in ProVision.
/// The ray accelerator uses the same immutable source in its rebased frame.
struct Arbor: Sendable {
    static let bark: UInt32 = 0x4000_0000
    static let leaf: UInt32 = 0x8000_0000
    let vertices: [PCVertex]
    let indices: [UInt32]
    private static let tree = Arbor(shrub: false, compact: false)
    private static let shrub = Arbor(shrub: true, compact: false)
    private static let smallTree = Arbor(shrub: false, compact: true)
    private static let smallShrub = Arbor(shrub: true, compact: true)

    static func mesh(for f: Feature, compact: Bool) -> Arbor? {
        if f.operation == .tree { return compact ? smallTree : tree }
        if f.operation == .shrub { return compact ? smallShrub : shrub }
        return nil
    }
    static func angle(_ f: Feature) -> Double {
        f.radians + Double((f.id % 811)) * 2 * .pi / 811
    }

    init(shrub: Bool, compact: Bool) {
        var random: UInt64 = shrub ? 39_501_457 : 39_138_591
        func unit() -> Float {
            random = random &* 2_862_933_555_777_941_757 &+ 3_037_000_493
            return Float(random >> 40) / 16_777_216
        }
        func signed() -> Float { unit() * 2 - 1 }
        func radial(_ angle: Float) -> F3 { F3(cos(angle), sin(angle), 0) }
        func sphere() -> F3 {
            let z = signed()
            return radial(unit() * 2 * .pi) * sqrt(max(0, 1 - z * z)) + F3(0, 0, z)
        }
        let vertical = F3(0, 0, 1)
        var v = [PCVertex]()
        var ix = [UInt32]()
        let n = shrub ? (compact ? 7 : 12) : (compact ? 11 : 19)
        v.reserveCapacity(n * 2330)
        ix.reserveCapacity(n * 3700)
        func vertex(_ p: F3, _ normal: F3, _ tag: UInt32) {
            v.append(PCVertex(position: (p.x, p.y, p.z), normal: (normal.x, normal.y, normal.z), face: tag))
        }
        func stick(_ p: F3, _ q: F3, _ start: Float, _ end: Float, _ count: Int = 5) {
            let z = normalize(q - p)
            let x = normalize(cross(z, abs(z.z) > 0.94 ? F3(0, 1, 0) : vertical))
            let y = cross(z, x)
            let base = UInt32(v.count)
            for i in 0..<count {
                let phi = 2 * Float.pi * Float(i) / Float(count)
                let d = x * cos(phi) + y * sin(phi)
                vertex(p + d * start, d, Self.bark)
                vertex(q + d * end, d, Self.bark)
                let a = base + UInt32(i * 2)
                let b = base + UInt32((i + 1) % count * 2)
                ix.append(contentsOf: [a, b, b + 1, a, b + 1, a + 1])
            }
        }
        func leaf(_ base: F3, _ dir: F3, _ length: Float, _ width: Float, _ shade: Float) {
            let blade = normalize(dir)
            let skew = normalize(cross(blade, abs(blade.z) > 0.94 ? F3(0, 1, 0) : vertical))
            let up = cross(blade, skew)
            let roll = signed() * 1.20
            let horizontal = skew * cos(roll) + up * sin(roll)
            let normal = normalize(cross(blade, horizontal))
            let mid = base + blade * (length * 0.45)
            let tip = base + blade * length + normal * (length * 0.17)
            let i = UInt32(v.count)
            let tag = Self.leaf | (UInt32(max(0, min(255, Int(shade * 255)))) << 16)
            vertex(base, normal, tag)
            vertex(mid - horizontal * width, normalize(normal - horizontal * 0.29), tag)
            vertex(tip, normalize(normal - blade * 0.25), tag)
            vertex(mid + horizontal * width, normalize(normal + horizontal * 0.29), tag)
            ix.append(contentsOf: [i, i + 1, i + 2, i, i + 2, i + 3])
        }
        let trunk0 = F3(0, 0, -1)
        let trunk1 = F3(0.023, -0.021, shrub ? -0.94 : -0.702)
        let trunk2 = F3(-0.028, 0.038, shrub ? -0.83 : -0.366)
        stick(trunk0, trunk1 + vertical * 0.035, 0.097, 0.069, 12)
        stick(trunk1 - vertical * 0.046, trunk2 + vertical * 0.025, 0.071, 0.046, 11)
        let center = F3(0, 0, shrub ? 0.025 : 0.37)
        let high: Float = shrub ? 0.86 : 0.61
        for i in 0..<n {
            let t = (Float(i) + 0.5) / Float(n)
            let angle = Float(i) * 2.399963 + signed() * 0.23
            let out = radial(angle)
            let z = 1.36 * t - 0.64
            let rad = (0.72 + 0.064 * signed()) * sqrt(1 - z * z)
            let cap = center + out * rad + vertical * (high * z)
            let p = trunk2 + (trunk1 - trunk2) * unit() * 0.56
            let elbow = p + (cap - p) * 0.42 + radial(angle + 1.2) * 0.047
            stick(p, elbow, 0.026, 0.016, 7)
            let forks = compact ? 2 : (shrub ? 3 : 4)
            for j in 0..<forks {
                var mass = cap + sphere() * F3(0.16, 0.16, 0.22 * high)
                if j == 0 { mass = cap - out * 0.31 + vertical * (high * 0.16) }
                if i == n - 1 && j == forks - 1 { mass = center + vertical * (high * 0.79) }
                stick(elbow, mass, 0.014, 0.004)
                let shoots = compact ? 4 : (shrub ? 7 : 10)
                for _ in 0..<shoots {
                    var direction = sphere()
                    direction.z = direction.z * 0.8 + 0.35
                    direction = normalize(direction)
                    let delta = direction * F3(0.245, 0.245, 0.32 * high) * (0.46 + 0.54 * unit())
                    let end = mass + delta
                    if !compact { stick(mass, end, 0.0037, 0.001, 3) }
                    let leaves = compact ? 9 : (shrub ? 12 : 16)
                    let tint = unit() * 0.66 + 0.15
                    for l in 0..<leaves {
                        let fraction = (Float(l) + 0.45) / Float(leaves)
                        let phi = Float(l) * 2.399963 + angle
                        let spot = mass + delta * fraction
                        let axis = normalize(direction + radial(phi) * 1.3 + sphere() * 0.72 + vertical * 0.37)
                        let width: Float = compact ? 0.068 : (shrub ? 0.043 : 0.028)
                        let length: Float = compact ? 0.24 : (shrub ? 0.148 : 0.124)
                        let size = 0.67 + unit() * 0.66
                        leaf(spot, axis, length * size, width * size, tint + signed() * 0.18)
                    }
                }
            }
        }
        // Keep the illustration within the user-specified total spread and
        // height by rescaling the entire tree, never clamping a triangle.
        let radius = v.reduce(Float(1)) { max($0, hypot($1.position.0, $1.position.1)) }
        let height = v.reduce(Float(2)) { max($0, $1.position.2 + 1) }
        for i in v.indices {
            let p = v[i].position
            v[i].position = (p.0 / radius, p.1 / radius, (p.2 + 1) * 2 / height - 1)
        }
        vertices = v
        indices = ix
    }

    func positioned(_ f: Feature, offset: Point3, body: UInt32, into output: UnsafeMutablePointer<PCVertex>) {
        let yaw = Self.angle(f)
        let c = Float(cos(yaw))
        let s = Float(sin(yaw))
        let scale = F3(f.size * 0.5)
        let shift = F3(offset)
        func rotate(_ x: F3) -> F3 { F3(c * x.x - s * x.y, s * x.x + c * x.y, x.z) }
        for i in vertices.indices {
            var v = vertices[i]
            let p = rotate(F3(v.position.0, v.position.1, v.position.2) * scale) + shift
            let n = normalize(rotate(F3(v.normal.0, v.normal.1, v.normal.2) / scale))
            v.position = (p.x, p.y, p.z)
            v.normal = (n.x, n.y, n.z)
            v.face |= body
            output[i] = v
        }
    }
}
