import Foundation
import simd

/// Promenade. Join saved views with checked, straight travel legs. Stop
/// before turning at a corner so camera smoothing cannot cut through a jamb.
struct ClientRoute: Sendable {
    struct Leg: Sendable {
        let start: Double
        let end: Double
        let from, to: WalkPose
        let label: String
        var traveling: Bool { from.position != to.position }
        func pose(at time: Double) -> WalkPose {
            let u = min(1, max(0, (time - start) / (end - start)))
            // A short constant-acceleration ramp at each end of a long
            // translation. Rotations ease independently along the short arc.
            let ramp = 0.19
            let f: Double
            if !traveling {
                f = u * u * (3 - 2 * u)
            } else if u < ramp {
                f = u * u / (2 * ramp * (1 - ramp))
            } else if u > 1 - ramp {
                f = 1 - (1 - u) * (1 - u) / (2 * ramp * (1 - ramp))
            } else {
                f = (u - 0.5 * ramp) / (1 - ramp)
            }
            var p = from
            p.position = from.position + (to.position - from.position) * f
            p.yaw = (from.yaw + (to.yaw - from.yaw).remainder(dividingBy: 2 * .pi) * f).remainder(dividingBy: 2 * .pi)
            p.pitch = from.pitch + (to.pitch - from.pitch) * f
            p.fieldOfView = from.fieldOfView + (to.fieldOfView - from.fieldOfView) * f
            p.eyeHeight = from.eyeHeight + (to.eyeHeight - from.eyeHeight) * f
            return p
        }
    }
    let path: [Leg]
    let plan: WalkPlan
    let distance: Double
    var duration: Double { path.last?.end ?? 0 }
    func leg(at seconds: Double) -> Leg {
        var i = 0
        var j = path.count - 1
        while i < j {
            let k = i + (j - i) / 2
            if path[k].end < seconds { i = k + 1 } else { j = k }
        }
        return path[i]
    }
    func pose(at seconds: Double) -> WalkPose { leg(at: seconds).pose(at: seconds) }
    init(project: Project, scene: KernelScene, stations: [ViewStation], speed: Double, pause: Double) throws {
        try check((2...24).contains(stations.count), "Select 2–24 viewpoints on a single level.")
        try check(
            (400...4000).contains(speed) && (0.25...8).contains(pause), "Check the tour speed and time at each stop.")
        guard let first = stations.first,
            let level = project.building?.levels.first(where: { $0.id == first.level }),
            stations.allSatisfy({ $0.level == level.id })
        else { throw CADFailure("Choose viewpoints on the same level.") }
        for station in stations { try station.validate() }
        let plan = try WalkPlan(
            project: project, scene: scene, level: level, eyeHeight: stations.map(\.eye).max() ?? 1580)
        self.plan = plan
        var all = [Leg]()
        var length = 0.0
        var pose = first.pose
        func advance(_ target: WalkPose, _ dt: Double, _ label: String) throws {
            let start = all.last?.end ?? 0
            guard dt > 0.000001 else { return }
            try check(
                start + dt <= 240 && all.count < 2048, "Shorten the tour to four minutes or choose closer viewpoints.")
            all.append(Leg(start: start, end: start + dt, from: pose, to: target, label: label))
            pose = target
        }
        func face(_ next: WalkPose, label: String) throws {
            let angle = abs((next.yaw - pose.yaw).remainder(dividingBy: 2 * .pi))
            let tilt = abs(next.pitch - pose.pitch)
            let dt = max(
                angle / 1.28, tilt / 0.95, abs(next.eyeHeight - pose.eyeHeight) / 510,
                abs(next.fieldOfView - pose.fieldOfView) / 21)
            if dt > 0.012 { try advance(next, max(0.28, dt), label) } else { pose = next }
        }
        for (i, station) in stations.enumerated() {
            try Task.checkCancellation()
            try check(
                plan.allows(station.position),
                "Viewpoint “\(station.name)” is obstructed at the tour's maximum eye height.")
            if i > 0 && simd_distance(pose.position, station.position) > 0.01 {
                let route = try plan.route(from: pose.position, to: station.position)
                for destination in route {
                    try check(plan.clearPath(pose.position, destination), "A route segment is no longer clear.")
                    let delta = destination - pose.position
                    let distance = simd_length(delta)
                    if distance < 0.01 { continue }
                    var target = pose
                    target.yaw = atan2(delta.y, delta.x)
                    target.pitch = -0.079
                    target.eyeHeight = station.eye
                    target.fieldOfView = station.fov
                    try face(target, label: station.name)
                    target.position = destination
                    try advance(target, max(0.16, distance / (speed * 0.81)), station.name)
                    length += distance
                }
            }
            try face(station.pose, label: station.name)
            try advance(station.pose, pause, station.name)
        }
        path = all
        distance = length
    }
}
