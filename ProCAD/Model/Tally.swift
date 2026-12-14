import Foundation
import simd

/// Tally measures static sheet coordinates. Even a snapped corner belongs to
/// the trace, so a model edit cannot silently change a contractor's mark-up.
enum TallyKind: UInt32, Sendable, Codable, CaseIterable, Identifiable {
    case run, region, count
    var id: UInt32 { rawValue }
    var title: String {
        switch self {
        case .run: "Linear run"
        case .region: "Polygon area"
        case .count: "Item count"
        }
    }
    var icon: String {
        switch self {
        case .run: "point.topleft.down.to.point.bottomright.curvepath"
        case .region: "pentagon"
        case .count: "number.circle"
        }
    }
    var minimum: Int {
        switch self {
        case .run: 2
        case .region: 3
        case .count: 1
        }
    }
    var basis: Basis {
        switch self {
        case .run: .length
        case .region: .area
        case .count: .count
        }
    }
}

enum TallySymbol: String, CaseIterable, Codable, Identifiable, Sendable {
    case marker = "Marker"
    case light = "Light"
    case outlet = "Outlet"
    case switchPoint = "Switch"
    case water = "Water"
    case drain = "Drain"
    case planting = "Plant"
    case post = "Post"
    var id: String { rawValue }
}

struct MeasuredPath: Equatable, Sendable, Codable {
    static let limit = 256
    let kind: TallyKind
    let points: [Point2]
    let length: Double
    let quantity: Double
    let label: Point2

    enum CodingKeys: String, CodingKey { case kind, points }
    init(_ kind: TallyKind, _ points: [Point2]) throws {
        try check(
            (kind.minimum...Self.limit).contains(points.count),
            "Use \(kind.minimum) to \(Self.limit) points for this measurement.")
        var result = PCTrace()
        var error = PCError()
        let ok = points.map(PCPoint.init).withUnsafeBufferPointer {
            pc_trace($0.baseAddress, UInt32($0.count), kind.rawValue, &result, &error)
        }
        guard ok else {
            throw CADFailure(
                withUnsafeBytes(of: error.message) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) })
        }
        self.kind = kind
        self.points = points
        length = result.length
        label = result.label.value
        switch kind {
        case .run: quantity = result.length
        case .region: quantity = result.area
        case .count: quantity = Double(points.count)
        }
    }
    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(values.decode(TallyKind.self, forKey: .kind), values.decode([Point2].self, forKey: .points))
    }

    func nearest(_ p: Point2) -> Int {
        points.indices.min { simd_distance_squared(points[$0], p) < simd_distance_squared(points[$1], p) } ?? 0
    }
    func hits(_ p: Point2, tolerance: Double) -> Bool {
        let limit = tolerance * tolerance
        if kind != .count && simd_distance_squared(label, p) < limit { return true }
        var a = kind == .region ? points[points.count - 1] : points[0]
        for b in points {
            if simd_distance_squared(b, p) <= limit { return true }
            if kind != .count && a != b {
                let v = b - a
                let r = min(1, max(0, dot(p - a, v) / simd_length_squared(v)))
                if simd_distance_squared(a + r * v, p) <= limit { return true }
            }
            a = b
        }
        return false
    }
}

struct TallyItem: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    var name: String
    var path: MeasuredPath
    var symbol: TallySymbol = .marker
    var allowance = 0.0
    var rate: Double?
    var quotedIn: DrawingUnits = .metric
    var assembly: PartID?

    func validate() throws {
        try check(
            (1...80).contains(name.trimmingCharacters(in: .whitespacesAndNewlines).count)
                && name.count <= 80 && !name.contains(where: { $0.isNewline }), "Enter a name of up to 80 characters.")
        try check(
            (0...100).contains(allowance) && (path.kind != .count || allowance == 0),
            "Use 0–100% extra material. Item counts are whole units.")
        if let rate {
            try check((0...1e9).contains(rate), "The unit price must be between zero and one billion USD.")
        }
    }
    func net(_ units: DrawingUnits) -> Double { path.quantity / path.kind.basis.factor(units) }
    func unitPrice(_ units: DrawingUnits) -> Double? {
        rate.map { $0 * (path.kind.basis.factor(units) / path.kind.basis.factor(quotedIn)) }
    }
    func formatted(_ units: DrawingUnits) -> String {
        let value = net(units)
        let label = value < 0.0005 ? "<0.001" : value.display(3)
        return label + " " + path.kind.basis.symbol(units)
    }
    var amount: Decimal? {
        guard let rate else { return nil }
        var raw = quantityDecimal(path.quantity) / quantityDecimal(path.kind.basis.factor(quotedIn))
        raw *= quantityDecimal(rate)
        raw *= (100 + quantityDecimal(allowance)) / 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &raw, 2, .plain)
        return rounded
    }
}

extension DrawingPage {
    var items: [TallyItem] { tally ?? [] }
    var showsTally: Bool { !items.isEmpty && !hidden.contains(.tally) }
    var unpriced: Int { items.filter { $0.rate == nil }.count }
    var pricedSubtotal: Decimal? {
        let costs = items.compactMap(\.amount)
        return costs.isEmpty ? nil : costs.reduce(0, +)
    }
    func validateTally() throws {
        try check(
            items.count <= 256 && Set(items.map(\.id)).count == items.count
                && Set(items.map(\.id)).isDisjoint(with: annotations.map(\.id))
                && items.reduce(0) { $0 + $1.path.points.count } <= 8192,
            "A sheet can contain 256 distinct measurements with at most 8,192 points in total.")
        for item in items { try item.validate() }
    }
}

enum TallyReport {
    static func csv(_ pages: [DrawingPage], units: DrawingUnits) throws -> Data {
        try check(pages.contains { !$0.items.isEmpty }, "No 2D measurements on the selected sheets.")
        var text =
            "Sheet,View,Ref,Item,Measure,Symbol,Unit,Net,Perimeter (\(Basis.length.symbol(units))),Allowance %,With allowance,Unit price USD,Extended USD,Layer visible\r\n"
        var subtotal = Decimal.zero
        var priced = 0
        var missing = 0
        for page in pages {
            try page.validateTally()
            for (i, item) in page.items.enumerated() {
                let path = item.path
                let shape = path.kind == .count ? item.symbol.rawValue : ""
                let perimeter = path.kind == .region ? String(path.length / Basis.length.factor(units)) : ""
                let amount = item.amount
                let price = item.unitPrice(units).map { String($0) } ?? ""
                let row = [
                    Delimited.text(page.number), page.kind.rawValue, String(i + 1), Delimited.text(item.name),
                    path.kind.title, shape, path.kind.basis.symbol(units), String(item.net(units)), perimeter,
                    String(item.allowance), String(item.net(units) * (1 + item.allowance / 100)), price,
                    amount.map { NSDecimalNumber(decimal: $0).stringValue } ?? "", page.showsTally ? "Yes" : "No",
                ]
                text += row.joined(separator: ",") + "\r\n"
                if let amount {
                    subtotal += amount
                    priced += 1
                } else {
                    missing += 1
                }
            }
        }
        let total = priced == 0 ? "" : NSDecimalNumber(decimal: subtotal).stringValue
        text += "Priced subtotal,,,,,,,,,,,,\(total),\r\n"
        text += "Unpriced items,,\(missing),,,,,,,,,,,\r\n"
        text +=
            "Manual 2D quantities only. Overlaps and repeated sheets count separately. Labor and tax excluded.,,,,,,,,,,,,,\r\n"
        return Data(text.utf8)
    }
}
