import Foundation

func reviewTests() throws {
    let kitchen = try Project.showroom()
    for rotate in [false, true] {
        let cfg = CutSettings(length: 3100, width: 1300, kerf: 4, trim: 6, rotate: rotate)
        let layout = try CutPlan(project: kitchen, settings: cfg)
        let expected = kitchen.features.filter { f in
            guard let category = f.component?.category else { return false }
            return [.cabinet, .counter, .backsplash].contains(category)
        }
        let ids = layout.sheets.flatMap { $0.cuts.map(\.id) } + layout.oversized.map(\.id)
        try expect(Set(ids) == Set(expected.map(\.id)) && ids.count == expected.count, "All pieces accounted for")
        try expect(!layout.oversized.isEmpty && layout.oversized.contains { $0.length == 4530 }, "Oversize countertop")
        for board in layout.sheets {
            try expect(
                board.yield <= 1.0 && board.yield > 0 && Set(board.cuts.map { $0.piece.key }).count == 1,
                "Correct stock separation")
            for (i, a) in board.cuts.enumerated() {
                try expect(
                    a.x >= 6 && a.y >= 6 && a.x + a.width <= board.length - 6 + 1e-6
                        && a.y + a.height <= board.width - 6 + 1e-6, "Edge trim")
                try expect(!a.rotated || rotate, "Rotation policy")
                for b in board.cuts.prefix(i) {
                    let gapX = max(a.x - b.x - b.width, b.x - a.x - a.width)
                    let gapY = max(a.y - b.y - b.height, b.y - a.y - a.height)
                    try expect(max(gapX, gapY) > 3.9999999, "No overlap and full kerf")
                }
            }
        }
        try expect(try CutPlan(project: kitchen, settings: cfg).csv() == layout.csv(), "Repeatable layout")
    }
    let site = Project.courtyard
    let stock = try CutPlan(
        project: site, settings: CutSettings(type: .linear, length: 6100, width: 0, kerf: 3, trim: 10))
    try expect(stock.oversized.count == 2 && stock.sheets.count == 6, "Linear stock groups")
    let schedule = OpeningSchedule(site)
    try expect(schedule.entries.count == 13 && schedule.entries.first?.mark == "W01", "Opening schedule")
    try expect(Delimited.text("=Test") == "\"'=Test\"", "Safe CSV text")
    let scene = try KernelScene.evaluate(site)
    let rooms = try Enclosures(site, scene: scene, level: site.building!.levels[0])
    try expect(rooms.rooms.count == 4, "Courtyard room count")
    var floors = site
    for r in rooms.rooms { floors.put(try r.floor(level: rooms.level, thickness: 15, finish: .oakBoards)) }
    let fill = try KernelScene.evaluate(floors, prior: scene)
    let total = rooms.rooms.reduce(0.0) { $0 + $1.area }
    let qty = Ledger(project: floors, scene: fill).lines.first { $0.category == .flooring }?.quantity
    try expect(abs((qty ?? 0) - total / 1e6) < 1e-9, "Net room flooring area")
    let report = try Coordination(site, scene: scene, token: CancelToken())
    try expect(
        report.excluded.isEmpty && report.collisions.isEmpty && report.unresolved == 0,
        "No positive overlaps in courtyard fixture")
    var copy = site
    var column = site.features.first { $0.component?.category == .column }!
    column.id = 1
    copy.features.append(column)
    let conflict = try Coordination(copy, scene: KernelScene.evaluate(copy), token: CancelToken())
    try expect(
        conflict.collisions.count == 1 && abs(conflict.collisions[0].volume - 160 * 160 * 2850) < 1e-6,
        "Interference report")
    print("Coordination, linear stock, sheet nesting and opening schedules passed")
}
