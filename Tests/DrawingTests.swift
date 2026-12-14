import CoreGraphics
import Foundation
import simd

func drawingTests() throws {
    var home = try Folio.decode(Folio.read(URL(fileURLWithPath: "Examples/Juniper House.procad")))
    let group = try KernelScene.evaluate(home)
    let level = home.building!.levels[0]
    let token = CancelToken()
    var book = home.sheets
    let set = book.set(for: home)
    try expect(set.count == 11, "Full house packet")
    let plan = book.page(.floor, level: level)
    let base = try Linework(project: home, scene: group, page: plan, token: token)
    try expect(base.openings.count == 9 && base.rooms.count == 2, "Level drawing openings and room areas")
    try expect(base.paths.contains { $0.kind == 3 }, "Section strokes present")
    let frame = PaperLayout(book: book, sheet: plan, model: base, project: home)
    try expect(
        frame.fits && frame.denominator > 0 && abs(frame.ratio * frame.denominator - 72 / 25.4) < 1e-10,
        "Exact paper scale")
    let point = Point2(-1210, 2304)
    try expect(simd_distance(frame.world(frame.paper(point)), point) < 1e-8, "Paper coordinate inverse")
    let wall = home.features.first { $0.component?.category == .wall }!
    let a = base.snap(wall.start, distance: 18, grid: 0)
    let b = base.snap(wall.end, distance: 18, grid: 0)
    try expect(
        a.body == wall.id && b.body == wall.id && a.reference == .start && b.reference == .end, "Typed wall snaps")
    var mark = DraftMark(kind: .dimension, a: a, b: b)
    mark.offset = -27
    var saved = plan
    saved.annotations.append(mark)
    book.save(saved)
    home.drawings = book
    try expect(try Folio.decode(Folio.encode(home)) == home, "Saved annotations and title block")
    let old = mark.dimension(home)
    var edited = home
    edited.features[0].size.x += 250
    try expect(mark.dimension(edited) == old + 250, "Dimension updates on resized wall")
    edited.features.removeFirst()
    try mustReject("Dangling dimension export") { try saved.validatesForIssue(edited) }
    let rejected = CancelToken()
    rejected.cancel()
    try mustReject("Cancellation of linework") {
        _ = try Linework(project: home, scene: group, page: plan, token: rejected)
    }
    var zoomed = plan
    zoomed.scale = 1
    try mustReject("No clipped prints") { try Bluebook(home, model: base, page: zoomed, book: book).validateExport() }
    var excess = saved
    excess.annotations[0].offset = -235
    try mustReject("Clipped annotation") { try Bluebook(home, model: base, page: excess, book: book).validateExport() }
    var broken = book
    broken.pages[0].annotations[0].a.position.x = .nan
    try mustReject("Nonfinite sheet pin") { try broken.validate() }
    for paper in PaperSize.allCases {
        var alt = book
        alt.paper = paper
        let f = PaperLayout(book: alt, sheet: plan, model: base, project: home)
        try expect(f.fits && f.page.size == paper.size, "Paper and scale \(paper.rawValue)")
    }
    func save(_ data: Data, _ name: String) throws {
        try data.write(to: URL(fileURLWithPath: ".build/" + name), options: .atomic)
    }
    for (style, name, pages) in [
        (SheetStyle.ink, "Juniper Drawings", set), (.blueprint, "Juniper Blueprints", set),
        (.finish, "Juniper Finishes", set),
    ] {
        book.style = style
        let clock = ContinuousClock.now
        let bytes = try Bluebook.pdf(home, scene: group, book: book, pages: pages, token: token)
        guard let src = CGDataProvider(data: bytes as CFData), let pdf = CGPDFDocument(src) else {
            throw CADFailure("Invalid sheet PDF")
        }
        try expect(pdf.numberOfPages == pages.count, "PDF page count")
        for i in 1...pages.count {
            try expect(pdf.page(at: i)?.getBoxRect(.mediaBox).size == book.paper.size, "PDF physical size")
        }
        print(
            "\(name) · \(pdf.numberOfPages) pages · \(bytes.count) bytes · \(clock.duration(to:.now).milliseconds.display(1)) ms"
        )
        try save(bytes, name + ".pdf")
        if style == .blueprint {
            let data = try Bluebook(home, model: base, page: plan, book: book).png(longEdge: 2040)
            try save(data, "blueprint.png")
        }
    }
    let test = Project.bearing
    let scene = try KernelScene.evaluate(test)
    let packet = try Bluebook.pdf(test, scene: scene, book: DrawingBook(), pages: book.set(for: test), token: token)
    try save(packet, "Bearing Drawings.pdf")
    print("Bluebook projection, linked dimensions, cancellation, print scales, multi-sheet PDF and PNG tests passed")
}
