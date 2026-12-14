import Foundation

/// A price identifies a finish and its application. Rotation and image repeat
/// affect the visualization only. Custom photos have their own persistent IDs.
struct FinishKey: Hashable, Codable, Sendable {
    let category: Category
    let name: String
    let pattern: SurfacePattern
    let sample: UUID?
    let tint: SIMD3<Float>
    let metal: Float
    let roughness: Float

    init(_ category: Category, _ finish: Finish) {
        self.category = category
        name = finish.name
        pattern = finish.pattern ?? .smooth
        sample = finish.sampleID
        tint = finish.rgb
        metal = finish.metal
        roughness = finish.roughness
    }
}

struct FinishRate: Equatable, Codable, Sendable {
    var key: FinishKey
    var units: DrawingUnits
    var price: Double
    var allowance: Double
    func converted(to units: DrawingUnits) -> Double {
        let basis = key.category.basis
        return price * (basis.factor(units) / basis.factor(self.units))
    }
}

struct FinishPricing: Equatable, Codable, Sendable {
    var examples = true
    var rates: [FinishRate] = []

    mutating func set(_ rate: FinishRate) throws {
        try Self.checkRate(rate)
        if let i = rates.firstIndex(where: { $0.key == rate.key }) {
            rates[i] = rate
        } else {
            try check(rates.count < 2048, "This document already contains 2,048 finish rates.")
            rates.append(rate)
        }
    }
    private static func checkRate(_ rate: FinishRate) throws {
        let k = rate.key
        try check(
            (1...128).contains(k.name.count) && (0...1).contains(k.metal)
                && (0.02...1).contains(k.roughness) && (0...2).allSatisfy { (0...1).contains(k.tint[$0]) },
            "Invalid finish price identifier.")
        try check(
            (0...1e9).contains(rate.price) && (0...100).contains(rate.allowance),
            "Enter a nonnegative unit price and an allowance from 0 to 100%.")
    }
    func validate() throws {
        try check(rates.count <= 2048 && Set(rates.map(\.key)).count == rates.count, "Invalid finish rate list.")
        for entry in rates { try Self.checkRate(entry) }
    }

    func line(_ category: Category, _ finish: Finish, units: DrawingUnits) -> FinishCost {
        let key = FinishKey(category, finish)
        let entered = rates.first(where: { $0.key == key })
        let price = entered ?? (examples ? Self.example(key) : nil)
        return FinishCost(
            key: key, finish: finish, units: units, rate: price,
            source: entered != nil ? .entered : (price == nil ? .missing : .example))
    }

    /// Explicitly fictional, round-number demonstration inputs in USD.
    /// No location, current supplier or market is implied. Custom samples
    /// always require a price unless the user copies in a takeoff rate.
    static func example(_ key: FinishKey) -> FinishRate? {
        let category = key.category
        guard key.sample == nil else { return nil }
        let ref: Finish
        if let standard =
            (Finish.library + [
                .plaster, Category.slab.finish,
                Category.stud.finish, Finish("Honed concrete", 0x97999B, 0.08, 0.66),
            ]).first(where: {
                key == FinishKey(category, $0)
            })
        {
            ref = standard
        } else {
            return nil
        }

        // Different installation scopes use different units. These rates
        // cover the visible finish allowance only, excluding installation.
        let price: Double
        switch category {
        case .tree: price = ref == .maple ? 285 : (ref == .olive ? 320 : 215)
        case .shrub: price = ref == .boxwood ? 28 : 45
        case .hedge: price = ref == .boxwood ? 34 : 48
        case .fence: price = ref == .cedar ? 25 : 21
        case .furniture: price = ref == .linenFabric ? 385 : 465
        case .doorLeaf: price = ref == .walnut ? 510 : 320
        case .glazing: price = ref == .tinted ? 32 : 23
        case .hardware:
            price = ref == .brass ? 12 : (ref == .copper ? 10 : 6)
        case .crown, .baseboard:
            switch key.pattern {
            case .oak, .walnut: price = 9
            default: price = ref == .cream || ref == .pearl ? 4 : 6
            }
        case .wall, .cabinet, .counter, .flooring, .backsplash, .cladding, .gableRoof, .shedRoof, .gableEnd, .deck,
            .paving, .lawn, .bed, .soffit, .ceiling:
            let base: Double
            switch key.pattern {
            case .marble: base = ref == .travertine ? 36 : 42
            case .soapstone: base = 52
            case .walnut: base = 16
            case .oak: base = 11
            case .oakBoards: base = 8
            case .darkBoards: base = 12
            case .herringbone: base = 17
            case .concrete: base = 6
            case .terrazzo: base = 21
            case .subway: base = ref == .subwayGreen ? 12 : 9
            case .porcelain: base = 5
            case .lap: base = ref == .cedar ? 10 : 7
            case .masonry: base = 13
            case .standingSeam: base = 12
            case .shingle: base = ref == .clay ? 9 : 14
            case .foliage: base = 10
            case .pavers: base = ref == .bluestone ? 17 : 12
            case .grass: base = ref == .meadow ? 3 : 2
            case .mulch: base = 1.25
            case .gravel: base = 3.50
            case .woven: base = 9
            case .glass: base = 23
            case .smooth:
                if category == .wall {
                    base = ref == .plaster ? 2 : (ref == .pearl ? 3 : 4)
                } else if ref.metal > 0.5 {
                    base = 14
                } else {
                    base = ref == .cream || ref == .pearl ? 6 : 8
                }
            }
            price = category == .counter ? base * 1.5 : base
        default: return nil
        }
        return FinishRate(key: key, units: .imperial, price: price, allowance: 0)
    }
}

extension Category {
    /// The top of an imported slab can serve as an entire floor finish until
    /// actual flooring components are added on that level.
    var finishScope: Category? {
        switch self {
        case .wall, .cabinet, .counter, .flooring, .backsplash, .crown, .baseboard, .hardware: self
        case .slab: .flooring
        case .gableRoof, .shedRoof, .gableEnd, .deck, .paving, .lawn, .bed, .cladding, .ceiling, .soffit, .tree, .shrub,
            .hedge, .fence, .furniture, .glazing, .doorLeaf:
            self
        default: nil
        }
    }
}

extension Feature {
    func quantityForFinish(body: PCBody, floors: Set<PartID>) -> Double? {
        guard let c = component else { return nil }
        switch c.category {
        case .slab: return floors.contains(c.level) ? nil : body.volume / size.z
        default:
            guard let scope = c.category.finishScope else { return nil }
            switch scope.basis {
            case .area: return componentArea(body.volume)
            case .length: return size.x
            case .count: return 1
            case .volume: return nil
            }
        }
    }
}
extension Project {
    var finishBook: FinishPricing {
        get { pricing ?? FinishPricing() }
        set { pricing = newValue }
    }
    var flooredLevels: Set<PartID> {
        Set(
            features.compactMap { f in
                guard f.visible, f.component?.category == .flooring else { return nil }
                return f.component?.level
            })
    }
}

func quantityDecimal(_ value: Double) -> Decimal {
    // Use the shortest round-trip decimal spelling of each input before
    // summation. This keeps 100.1 + 200.2 identical to 300.3 even in an
    // unpriced line, and avoids cancellation from removing a large subset.
    Decimal(string: String(value), locale: Locale(identifier: "en_US_POSIX")) ?? Decimal(value)
}

struct FinishCost: Identifiable, Sendable {
    enum Source: String, Sendable {
        case entered = "Entered"
        case example = "Example"
        case missing = "Unpriced"
    }
    let key: FinishKey
    let finish: Finish
    var a = Decimal.zero
    var b = Decimal.zero
    let units: DrawingUnits
    let rate: FinishRate?
    let source: Source
    var id: FinishKey { key }
    var symbol: String { key.category.basis.symbol(units) }
    var displayedRate: Double? { rate?.converted(to: units) }
    var waste: Double { rate?.allowance ?? 0 }
    var changed: Bool { a != b }

    /// Convert quantities *to the quoted unit*, extend with the allowance,
    /// then round each line once to USD cents in both alternatives.
    private func amount(_ quantity: Decimal) -> Decimal? {
        if quantity == 0 { return 0 }
        guard let rate else { return nil }
        var result = quantity / quantityDecimal(key.category.basis.factor(rate.units))
        result *= quantityDecimal(rate.price)
        result *= (100 + quantityDecimal(rate.allowance)) / 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &result, 2, .plain)
        return rounded
    }
    var quantityA: Double { NSDecimalNumber(decimal: a).doubleValue / key.category.basis.factor(units) }
    var quantityB: Double { NSDecimalNumber(decimal: b).doubleValue / key.category.basis.factor(units) }
    var amountA: Decimal? { amount(a) }
    var amountB: Decimal? { amount(b) }
    var change: Decimal? {
        if !changed { return 0 }
        guard let old = amountA, let new = amountB else { return nil }
        return new - old
    }
}

struct FinishComparison: Sendable {
    let lines: [FinishCost]
    let units: DrawingUnits
    let exampleCount: Int
    let missingChanges: Int
    let omitted: Int
    let usesSlab: Bool
    let skippedSlab: Bool
    let subtotalA: Decimal
    let subtotalB: Decimal
    let missingA: Int
    let missingB: Int
    var partial: Bool { missingA > 0 || missingB > 0 }
    var delta: Decimal? { lines.isEmpty || missingChanges > 0 ? nil : subtotalB - subtotalA }
    var legend: String {
        if lines.isEmpty { return "No finish quantities" }
        if exampleCount > 0 { return "Illustrative USD · includes example rates" }
        return partial ? "Partial · unpriced finishes" : "Entered rates · USD"
    }

    init(a: Project, b: Project, scene: KernelScene) {
        let book = b.finishBook
        let overrides = Dictionary(uniqueKeysWithValues: book.rates.map { ($0.key, $0) })
        let units = b.units
        self.units = units
        var rows: [FinishKey: FinishCost] = [:]
        var unclassified = Set<PartID>()
        var slab = false
        var skipped = false
        func collect(_ value: Project, isA: Bool) {
            let levels = value.flooredLevels
            for f in value.features where f.visible {
                guard let c = f.component, let category = c.category.finishScope,
                    let body = scene.body(f.id)
                else {
                    unclassified.insert(f.id)
                    continue
                }
                guard let quantity = f.quantityForFinish(body: body, floors: levels) else {
                    if c.category == .slab { skipped = true }
                    continue
                }
                if c.category == .slab { slab = true }
                let key = FinishKey(category, f.finish)
                if rows[key] == nil {
                    let override = overrides[key]
                    let quote = override ?? (book.examples ? FinishPricing.example(key) : nil)
                    rows[key] = FinishCost(
                        key: key, finish: f.finish, units: units, rate: quote,
                        source: override != nil ? .entered : (quote == nil ? .missing : .example))
                }
                if isA { rows[key]?.a += quantityDecimal(quantity) } else { rows[key]?.b += quantityDecimal(quantity) }
            }
        }
        collect(a, isA: true)
        collect(b, isA: false)
        let sorted = rows.values.sorted {
            let lhs = ($0.key.category.rawValue, $0.key.name, $0.key.sample?.uuidString ?? "")
            let rhs = ($1.key.category.rawValue, $1.key.name, $1.key.sample?.uuidString ?? "")
            return lhs < rhs
        }
        lines = sorted
        usesSlab = slab
        skippedSlab = skipped
        omitted = unclassified.count
        exampleCount = sorted.filter { $0.source == .example }.count
        missingA = sorted.filter { $0.amountA == nil }.count
        missingB = sorted.filter { $0.amountB == nil }.count
        missingChanges = sorted.filter { $0.change == nil }.count
        subtotalA = sorted.reduce(Decimal.zero) { $0 + ($1.amountA ?? 0) }
        subtotalB = sorted.reduce(Decimal.zero) { $0 + ($1.amountB ?? 0) }
    }
    static func money(_ value: Decimal?, signed: Bool = false) -> String {
        guard let value else { return "Unpriced" }
        let text = abs(value).formatted(.currency(code: "USD").locale(Locale(identifier: "en_US")))
        return (value < 0 ? "−" : (value > 0 && signed ? "+" : "")) + text
    }
    var deltaText: String { lines.isEmpty ? "—" : Self.money(delta, signed: true) }
    func csv(labels: (String, String)) -> Data {
        let num: (Decimal?) -> String = { amount in amount.map { NSDecimalNumber(decimal: $0).stringValue } ?? "" }
        var text = "ProCAD finish comparison,\(Delimited.text(legend))\r\n"
        text += "A,\(Delimited.text(labels.0))\r\nB,\(Delimited.text(labels.1))\r\n"
        text += "Omitted non-finish bodies,\(omitted)\r\nUnpriced changes,\(missingChanges)\r\n"
        if usesSlab { text += "Flooring includes full slab footprints where finish floors are absent.\r\n" }
        if skippedSlab { text += "Levels with separate flooring exclude slab tops.\r\n" }
        text += "Materials only. Verify actual supplier prices and modeled quantities. Labor and tax excluded.\r\n\r\n"
        text +=
            "Scope,Finish,Unit,Quantity A,Quantity B,Allowance %,Price USD,Source,Subtotal A USD,Subtotal B USD,Change USD\r\n"
        for row in lines {
            let fields = [
                row.key.category.rawValue, Delimited.text(row.key.name), row.symbol,
                row.quantityA.display(6), row.quantityB.display(6), row.waste.display(3),
                row.displayedRate?.display(6) ?? "", row.source.rawValue, num(row.amountA), num(row.amountB),
                num(row.change),
            ]
            text += fields.joined(separator: ",") + "\r\n"
        }
        text += "Priced subtotals,,,,,,,,\(num(subtotalA)),\(num(subtotalB)),\(num(delta))\r\n"
        return Data(text.utf8)
    }
}

/// Price a prospective swatch by changing only the affected grouped
/// quantities. Preserve line-level rounding for the whole model.
struct SwatchForecast {
    private let base: [FinishKey: FinishCost]
    private let scope: Category
    private let amount: Decimal
    private let total: Decimal
    private let missing: Int
    private let book: FinishPricing
    private let units: DrawingUnits
    init?(_ quote: FinishComparison, project: Project, scene: KernelScene, ids: [Int]) {
        guard let index = ids.first, let role = project.features[index].component?.category.finishScope else {
            return nil
        }
        let levels = project.flooredLevels
        var reduced = Dictionary(uniqueKeysWithValues: quote.lines.map { ($0.key, $0) })
        var sum = Decimal.zero
        for i in ids {
            let f = project.features[i]
            guard f.visible, f.component?.category.finishScope == role, let b = scene.body(f.id),
                let n = f.quantityForFinish(body: b, floors: levels)
            else { return nil }
            let key = FinishKey(role, f.finish)
            guard var row = reduced[key] else { return nil }
            let value = quantityDecimal(n)
            row.b -= value
            reduced[key] = row
            sum += value
        }
        scope = role
        amount = sum
        book = project.finishBook
        units = quote.units
        base = reduced
        var priced = Decimal.zero
        var unpriced = 0
        for row in reduced.values {
            if let d = row.change { priced += d } else { unpriced += 1 }
        }
        total = priced
        missing = unpriced
    }
    func delta(applying finish: Finish) -> Decimal? {
        let key = FinishKey(scope, finish)
        var modified = base[key] ?? book.line(scope, finish, units: units)
        let previous = modified.change
        guard missing == (previous == nil ? 1 : 0) else { return nil }
        modified.b += amount
        guard let updated = modified.change else { return nil }
        return total - (previous ?? 0) + updated
    }
}
