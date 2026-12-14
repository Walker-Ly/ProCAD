import Foundation
import simd

/// Shortest-path search on a bounded local grid. Every connection, including
/// smoothing and the first/last partial step, is checked against real inflated
/// obstacles. A coarse grid may fail to find an unusually tight route. It can
/// never authorize a shortcut through solid material.
private struct RouteHeap {
    struct Entry {
        let index: Int
        let distance: Double
        let score: Double
    }
    private var storage: [Entry] = []
    mutating func insert(_ item: Entry) {
        var i = storage.count
        storage.append(item)
        while i > 0 {
            let parent = (i - 1) / 2
            if storage[parent].score <= item.score { break }
            storage[i] = storage[parent]
            i = parent
        }
        storage[i] = item
    }
    mutating func pop() -> Entry? {
        guard let best = storage.first, let last = storage.popLast() else { return nil }
        if !storage.isEmpty {
            var i = 0
            while i * 2 + 1 < storage.count {
                var child = i * 2 + 1
                if child + 1 < storage.count && storage[child + 1].score < storage[child].score { child += 1 }
                if last.score <= storage[child].score { break }
                storage[i] = storage[child]
                i = child
            }
            storage[i] = last
        }
        return best
    }
}

extension WalkPlan {
    func clearPath(_ p: Point2, _ q: Point2) -> Bool {
        guard allows(p) && allows(q) else { return false }
        return !obstacles.contains { $0.entry(p, q - p, padding: Self.radius) != nil }
    }
    func route(from a: Point2, to b: Point2) throws -> [Point2] {
        try Task.checkCancellation()
        try check(allows(a) && allows(b), "Choose clear floor space, away from walls and furnishings.")
        if clearPath(a, b) { return [b] }
        let cell = max(90.0, max(span.x, span.y) / 240)
        let w = max(1, Int(ceil(span.x / cell)))
        let h = max(1, Int(ceil(span.y / cell)))
        let total = w * h
        let pitch = span / Point2(Double(w), Double(h))
        func position(_ i: Int) -> Point2 { lo + (Point2(Double(i % w), Double(i / w)) + 0.5) * pitch }
        func xIndex(_ x: Double) -> Int { min(w - 1, max(0, Int(floor((x - lo.x) / pitch.x)))) }
        func yIndex(_ y: Double) -> Int { min(h - 1, max(0, Int(floor((y - lo.y) / pitch.y)))) }
        var bins = Array(repeating: [Int](), count: total)
        var closed = Array(repeating: false, count: total)
        var visits = 0
        for (index, box) in obstacles.enumerated() {
            if index.isMultiple(of: 64) { try Task.checkCancellation() }
            let radius = Point2(repeating: Self.radius)
            let footprint =
                simd_abs(box.axis) * (box.half.x + radius.x) + simd_abs(box.perpendicular) * (box.half.y + radius.y)
                + pitch
            let low = box.center - footprint
            let high = box.center + footprint
            let left = xIndex(low.x)
            let right = xIndex(high.x)
            let bottom = yIndex(low.y)
            let top = yIndex(high.y)
            visits += (right - left + 1) * (top - bottom + 1)
            try check(
                visits <= 3_000_000,
                "Route search is too dense. Hide unnecessary components or place the viewpoint with Option-click.")
            for y in bottom...top {
                for x in left...right {
                    let i = y * w + x
                    if closed[i] { continue }
                    if box.clearance(position(i)) <= Self.radius + 0.01 {
                        closed[i] = true
                    } else {
                        bins[i].append(index)
                    }
                }
            }
        }
        func nearby(_ p: Point2) -> [Int] {
            let x = xIndex(p.x)
            let y = yIndex(p.y)
            var available = [Int]()
            for j in max(0, y - 2)...min(h - 1, y + 2) {
                for k in max(0, x - 2)...min(w - 1, x + 2) {
                    let n = j * w + k
                    if !closed[n] && clearPath(p, position(n)) { available.append(n) }
                }
            }
            return available
        }
        let targets = Set(nearby(b))
        var distance = Array(repeating: Double.infinity, count: total)
        var prior = Array(repeating: -1, count: total)
        var queue = RouteHeap()
        for i in nearby(a) {
            let p = position(i)
            distance[i] = simd_distance(p, a)
            queue.insert(.init(index: i, distance: distance[i], score: distance[i] + simd_distance(p, b)))
        }
        var found: Int?
        var expanded = 0
        while let current = queue.pop() {
            let i = current.index
            if closed[i] || current.distance > distance[i] { continue }
            if targets.contains(i) {
                found = i
                break
            }
            expanded += 1
            if expanded.isMultiple(of: 128) { try Task.checkCancellation() }
            closed[i] = true
            let p = position(i)
            let x = i % w
            let y = i / w
            for j in max(0, y - 1)...min(h - 1, y + 1) {
                for k in max(0, x - 1)...min(w - 1, x + 1) {
                    let n = j * w + k
                    if closed[n] { continue }
                    let q = position(n)
                    let cost = distance[i] + simd_distance(p, q)
                    if cost >= distance[n] { continue }
                    if bins[i].contains(where: { obstacles[$0].entry(p, q - p, padding: Self.radius) != nil }) {
                        continue
                    }
                    prior[n] = i
                    distance[n] = cost
                    queue.insert(.init(index: n, distance: cost, score: cost + simd_distance(q, b)))
                }
            }
        }
        guard var i = found else {
            throw CADFailure("No clear walking route found. Check the openings or Option-click to jump.")
        }
        var reverse = [b]
        while i >= 0 {
            reverse.append(position(i))
            i = prior[i]
        }
        reverse.append(a)
        let raw = Array(reverse.reversed())
        var result = [Point2]()
        i = 0
        while i < raw.count - 1 {
            try Task.checkCancellation()
            var far = min(i + 80, raw.count - 1)
            while far > i + 1 && !clearPath(raw[i], raw[far]) { far -= 1 }
            try check(clearPath(raw[i], raw[far]), "A wall interrupts this route.")
            result.append(raw[far])
            i = far
        }
        return result
    }
}
