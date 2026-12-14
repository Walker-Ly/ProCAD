import Foundation
import simd

func gradeTests() throws {
    let home = try Project.hillside()
    let feature = home.features[0]
    let level = home.building!.levels[0]
    let grid = feature.grade!
    let input = grid.csv(feature)
    let decoded = try GradeGrid.read(input, level: level)
    try expect(decoded.grade == grid, "Spot grid CSV")
    try expect(try Folio.decode(Folio.encode(home)) == home, "Native survey round trip")
    let scene = try KernelScene.evaluate(home)
    let token = CancelToken()
    let stats = try GradeStudy(scene, terrain: feature, token: token)
    let walk = try WalkPlan(project: home, scene: scene, level: level)
    try expect(walk.eyeLevel(at: .zero).elevation == 1045, "Eye follows the regular grid")
    let low = walk.eyeLevel(at: Point2(-12000, -8000))
    let high = walk.eyeLevel(at: Point2(12000, 8000))
    try expect(high.elevation - low.elevation == 1090, "Visitor follows the full height range")
    var landscaping = home
    landscaping.put(.part(.tree, level: level))
    try expect(
        landscaping.placeOnGrade(feature) == 1 && landscaping.features.last?.origin.z == 1045,
        "Set plant base from terrain")
    let hit = scene.hitTest(
        project: home, origin: Point3(0, 0, 4000), direction: Point3(0, 0, -1), radius: 0, maxZ: .infinity,
        filter: .body)
    try expect(abs((hit?.point.z ?? 0) - 1045) < 0.001, "Terrain point picking")
    try expect(
        stats.cut > 0 && stats.fill > 0 && stats.area > stats.footprint && !stats.contours.isEmpty, "Grading study")
    try expect(stats.footprint == 384e6 && stats.low == 500 && stats.high == 1590, "True spot datum")
    let snapshot = String(decoding: stats.report(.metric), as: UTF8.self)
    try expect(snapshot.contains("m³") && snapshot.contains("Steepest triangle"), "Earthwork CSV")
    var survey = home
    survey.features[0].grade!.proposed = false
    let existing = try KernelScene.evaluate(survey, prior: scene)
    let before = try GradeStudy(existing, terrain: survey.features[0], token: token)
    try expect(
        abs((scene.bodies[0].volume - existing.bodies[0].volume) - stats.net) < 0.01,
        "Volume change equals net earthwork")
    try expect(before.net == stats.net && abs(before.high - stats.high) > 0.1, "Existing elevation field")
    let x = try grid.resampled(columns: 13, rows: 9)
    for (i, value) in grid.elevations.enumerated() {
        try expect(simd_distance(x.interpolate(at: grid.position(i)), value) < 1e-8, "Resampling at a shared station")
    }
    var ramp = grid
    ramp.applyPlane(base: 1000, xPercent: 5, yPercent: -5, size: feature.size)
    let center = ramp.interpolate(at: Point2(0.5, 0.5))
    try expect(abs(center.y - 1200) < 1e-9, "Plane at center")
    for csv in [
        "", "x,y,z\n0,0,0", "x_mm,y_mm,existing_mm\n0,0,3\n0,0,2\n1,0,3\n1,1,0",
        "x_mm,y_mm,existing_mm\n0,0,2\n1,0,3\n0,1,4\n1,1,nan",
        "x_mm,y_mm,existing_mm\n0,0,2\n1,0,3\n0,1,4\n1,1,5\n3,1,7\n3,0,8",
        "x_mm,y_mm,existing_mm\n0,0,2\n1,0,3\n0,1,4\n1,2,5",
    ] {
        try mustReject("Malformed site survey") { _ = try GradeGrid.read(Data(csv.utf8), level: level) }
    }
    let page = DrawingPage(kind: .grading)
    let plate = try Linework(project: home, scene: scene, page: page, token: token)
    try expect(
        plate.grades.count == 1 && plate.grades[0].study.contours.count == stats.contours.count,
        "Contours passed to drawing")
    var book = DrawingBook()
    book.style = .finish
    book.author = "ProCAD"
    book.job = "HT-001"
    book.issue = "Grading study"
    let drawing = Bluebook(home, model: plate, page: page, book: book)
    let dxf = try drawing.outlines()
    let outline = try DXF.decode(dxf, name: "Contours")
    try expect(
        outline.layers.contains("C-TOPO") && outline.segments.count == stats.contours.count + 4, "Contour DXF layers")
    let pdf = try Bluebook.pdf(home, scene: scene, book: book, pages: [page], token: token)
    for (name, data) in [
        ("Hillside Terrace.procad", try Folio.encode(home)), ("Hillside Stations.csv", input),
        ("Hillside Contours.dxf", dxf), ("Hillside Earthwork.csv", stats.report(.metric)),
        ("Hillside Grading.pdf", pdf),
    ] {
        try data.write(to: URL(fileURLWithPath: ".build/" + name))
    }
    print("Contour grading solids, cut and fill balance, elevations, CSV validation, PDF and DXF passed")
}
