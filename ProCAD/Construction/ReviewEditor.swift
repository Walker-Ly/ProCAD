import SwiftUI
import UniformTypeIdentifiers
import simd

enum ReviewTool: String, CaseIterable {
    case rooms = "Rooms"
    case cuts = "Cut planner"
    case coordination = "Interferences"
    case schedule = "Openings"
}

struct ReviewEditor: View {
    @ObservedObject var studio: Studio
    @State var tool: ReviewTool
    @State private var report: Coordination?
    @State private var token: CancelToken?
    @State private var settings = CutSettings()
    @State private var preview: CutPlan?
    @State private var sheet = 0
    @State private var reportError: String?
    @State private var roomSet: Enclosures?
    @State private var roomLevel: PartID?
    @State private var roomNumber = 0
    @State private var thickness = 16.0
    @State private var floorFinish = Finish.oakBoards
    @State private var schedule: OpeningSchedule?
    @State private var computing = false
    @State private var showExcluded = false
    private var units: DrawingUnits { studio.project.units }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "checklist").foregroundStyle(Ink.blue).font(.system(size: 18))
                Text("Review").font(.system(size: 17, weight: .semibold))
                Picker("Tool", selection: $tool) {
                    ForEach(ReviewTool.allCases, id: \.self) { t in Text(t.rawValue).tag(t) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 465)
                Spacer()
                Text("Visible bodies").font(.callout).foregroundStyle(Ink.hint)
            }.padding(18)
            Separator()
            Group {
                switch tool {
                case .rooms: roomPanel
                case .cuts: cutting
                case .coordination: coordination
                case .schedule: openings
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if let reportError {
                Text(reportError).foregroundStyle(Ink.amber).padding(.horizontal, 16).padding(.bottom, 7)
            }
            Separator()
            HStack {
                if computing { ProgressView().controlSize(.small) }
                Button("Export CSV…", action: export).disabled(computing || !canExport)
                Spacer()
                Button("Done") { studio.editor = nil }.keyboardShortcut(.cancelAction)
            }.controlSize(.large).padding(.horizontal, 19).padding(.vertical, 12)
        }
        .frame(width: 938, height: 606)
        .task(id: tool) {
            reportError = nil
            if tool == .schedule { schedule = OpeningSchedule(studio.project) }
            if tool == .coordination && report == nil { await checkClashes() }
        }
        .onDisappear { token?.cancel() }
    }
    private var canExport: Bool {
        switch tool {
        case .rooms: roomSet?.rooms.isEmpty == false
        case .cuts: preview != nil
        case .coordination: report != nil
        case .schedule: schedule?.entries.isEmpty == false
        }
    }
    private func export() {
        let data: Data?
        switch tool {
        case .rooms: data = roomSet?.csv()
        case .cuts: data = preview?.csv()
        case .coordination: data = report?.csv()
        case .schedule: data = schedule?.csv()
        }
        guard let data else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = studio.title + " – " + tool.rawValue + ".csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try data.write(to: url, options: .atomic)
            studio.status = "Saved " + url.lastPathComponent
        } catch { reportError = error.localizedDescription }
    }
    private func checkClashes() async {
        guard let scene = studio.scene else { return }
        let value = studio.project
        let flag = CancelToken()
        token = flag
        computing = true
        defer {
            computing = false
            token = nil
        }
        do {
            let result = try await withTaskCancellationHandler {
                try await Task.detached(priority: .userInitiated) { try Coordination(value, scene: scene, token: flag) }
                    .value
            } onCancel: {
                flag.cancel()
            }
            if !Task.isCancelled { report = result }
        } catch { if !Task.isCancelled { reportError = error.localizedDescription } }
    }
    @ViewBuilder private var coordination: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let report {
                HStack(spacing: 18) {
                    metric("Interferences", String(report.collisions.count))
                    metric("Covered bodies", String(report.scope))
                    metric("Candidate pairs", String(report.checked))
                    metric("Unresolved", String(report.unresolved))
                    metric("Excluded", String(report.excluded.count))
                }
                Text(
                    "Tests positive overlap of supported prismatic solids, including openings. Face contact alone is allowed. Curves, arbitrary profiles and trim can be excluded."
                )
                .foregroundStyle(Ink.hint).font(.callout)
                if !report.excluded.isEmpty {
                    DisclosureGroup("Excluded shapes (\(report.excluded.count))", isExpanded: $showExcluded) {
                        ScrollView {
                            Text(report.excluded.joined(separator: ", ")).font(.callout).frame(
                                maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 70)
                    }.foregroundStyle(Ink.amber)
                }
                Separator()
                if report.collisions.isEmpty {
                    empty(
                        "No confirmed overlap among covered bodies",
                        detail: report.excluded.isEmpty && report.unresolved == 0
                            ? "This test checks occupied volume only. It does not evaluate required clearances."
                            : "Review excluded components and unresolved pairs separately.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(report.collisions) { hit in
                                HStack(spacing: 10) {
                                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.amber)
                                    Text(hit.left.name).frame(width: 210, alignment: .leading)
                                    Image(systemName: "arrow.left.arrow.right").foregroundStyle(Ink.hint)
                                    Text(hit.right.name).frame(width: 210, alignment: .leading)
                                    Spacer()
                                    Text((hit.volume / 1000).display(4) + " cm³").monospacedDigit()
                                    Button("Isolate pair") {
                                        studio.editor = nil
                                        studio.isolate([hit.left.id, hit.right.id])
                                    }
                                }.lineLimit(1).padding(9).insetWell()
                            }
                        }
                    }
                }
            } else {
                Spacer()
            }
        }.padding(18)
    }
    private func metric(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTag(title)
            Text(text).font(.system(size: 19, weight: .semibold)).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading).padding(13).insetWell()
    }
    private func empty(_ title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(detail).font(.callout).foregroundStyle(Ink.hint).multilineTextAlignment(.center)
        }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    @ViewBuilder private var openings: some View {
        if let schedule, !schedule.entries.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Rough openings by visible wall · \(schedule.entries.count) total").fontWeight(.semibold)
                HStack {
                    Text("Mark").frame(width: 58, alignment: .leading)
                    Text("Wall · level").frame(width: 204, alignment: .leading)
                    ForEach(["Width", "Height", "Sill", "Head"], id: \.self) { label in
                        Text(label).frame(width: 112, alignment: .trailing)
                    }
                    Spacer()
                }.font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.hint).padding(.horizontal, 10)
                Separator()
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(schedule.entries) { record in
                            let a = record.aperture
                            HStack {
                                Text(record.mark).foregroundStyle(Ink.blue).frame(width: 58, alignment: .leading)
                                Text(record.wall.name + " · " + record.level).frame(width: 204, alignment: .leading)
                                ForEach(
                                    Array([a.width, a.height, a.sill, a.sill + a.height].enumerated()), id: \.offset
                                ) { _, v in
                                    Text(units.length(v)).frame(width: 112, alignment: .trailing)
                                }
                                Spacer()
                                Button("Locate") {
                                    studio.editor = nil
                                    studio.selection = Selection(id: record.wall.id)
                                    studio.fit(only: record.wall.id)
                                }
                            }.font(.system(size: 12)).monospacedDigit().lineLimit(1).padding(9).insetWell()
                        }
                    }
                }
                Text(
                    "Marks follow visible wall order. Sill and head are relative to each wall base. CSV dimensions use millimeters."
                ).font(.callout).foregroundStyle(Ink.hint)
            }.padding(18)
        } else {
            empty("No visible wall openings", detail: "Select a wall and choose Openings in the inspector.")
        }
    }
    private var cutting: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 13) {
                Picker("Stock", selection: $settings.type) {
                    ForEach(StockType.allCases, id: \.self) { t in Text(t.rawValue).tag(t) }
                }.pickerStyle(.segmented).labelsHidden().onChange(of: settings.type) { _, type in
                    settings.length = type == .linear ? 6100 : 2440
                }
                LengthField("Length", $settings.length, units)
                if settings.type == .panel { LengthField("Width", $settings.width, units) }
                LengthField("Kerf", $settings.kerf, units)
                LengthField("End trim", $settings.trim, units)
                if settings.type == .panel { Toggle("Allow 90° rotation", isOn: $settings.rotate) }
                Separator()
                Text(
                    settings.type == .linear
                        ? "Beams, columns, studs, joists and trim are grouped by section and finish."
                        : "Cabinet boards, counters and backsplash panels are grouped by thickness and finish. With rotation off, the long edge follows the sheet."
                )
                .font(.callout).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
                Text("Planning estimate. Confirm grain, joinery, actual stock and field dimensions before fabrication.")
                    .font(.callout).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
                Spacer()
            }.padding(17).frame(width: 265)
            Separator(vertical: true)
            VStack(spacing: 10) {
                if let plan = preview, plan.count + plan.oversized.count > 0 {
                    HStack(spacing: 8) {
                        metric("Blanks", String(plan.sheets.count))
                        metric("Placed", String(plan.count))
                        metric("Yield", (plan.utilization * 100).display(1) + "%")
                        metric("Oversized", String(plan.oversized.count))
                    }
                    if !plan.oversized.isEmpty {
                        Text(
                            "Excluded from yield · " + plan.oversized.prefix(3).map(\.label).joined(separator: ", ")
                                + (plan.oversized.count > 3 ? "…" : "")
                        )
                        .lineLimit(2).font(.system(size: 11)).foregroundStyle(Ink.amber)
                    }
                    if plan.sheets.indices.contains(sheet) {
                        let blank = plan.sheets[sheet]
                        HStack {
                            Stepper(
                                "Blank \(sheet+1) / \(plan.sheets.count)", value: $sheet,
                                in: 0...(plan.sheets.count - 1)
                            ).fixedSize()
                            Spacer()
                            if let p = blank.cuts.first?.piece {
                                Text(p.material + " · " + units.length(p.thickness) + " thick").foregroundStyle(
                                    Ink.hint)
                            }
                        }
                        layout(blank)
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(blank.cuts) { c in
                                    HStack {
                                        Text("#\(c.piece.number)").foregroundStyle(Ink.blue).frame(
                                            width: 49, alignment: .leading)
                                        Text(c.piece.label).lineLimit(1)
                                        Spacer()
                                        Text(units.length(c.piece.length) + " × " + units.length(c.piece.width))
                                            .monospacedDigit()
                                        if c.rotated { Image(systemName: "rotate.right") }
                                    }.font(.system(size: 11)).padding(5)
                                }
                            }
                        }.frame(height: 97)
                    } else {
                        empty("All pieces exceed stock", detail: "Increase stock size or change the scope.")
                    }
                } else {
                    empty(
                        "No matching components",
                        detail: "Choose sheet goods for cabinets and counters, or linear stock for framing.")
                }
            }.padding(16)
        }
        .task(id: settings) {
            let project = studio.project
            let config = settings
            computing = true
            reportError = nil
            preview = nil
            sheet = 0
            defer { if !Task.isCancelled { computing = false } }
            do {
                try await Task.sleep(for: .milliseconds(120))
                let task = Task.detached(priority: .userInitiated) { try CutPlan(project: project, settings: config) }
                let plan = try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
                try Task.checkCancellation()
                preview = plan
            } catch is CancellationError { return } catch { reportError = error.localizedDescription }
        }
        .onDisappear { computing = false }
    }

    private func layout(_ stock: StockLayout) -> some View {
        Canvas { ctx, size in
            let k = min((size.width - 24) / stock.length, (size.height - 16) / stock.width)
            let w = stock.length * k
            let h = max(20, stock.width * k)
            let x = (size.width - w) / 2
            let y = (size.height - h) / 2
            let blank = Path(CGRect(x: x, y: y, width: w, height: h))
            ctx.fill(blank, with: .color(Ink.bar))
            ctx.stroke(blank, with: .color(Ink.hint), lineWidth: 1)
            for (index, c) in stock.cuts.enumerated() {
                let r = CGRect(
                    x: x + c.x * k, y: y + c.y * k, width: c.width * k,
                    height: settings.type == .linear ? h : c.height * k)
                let shape = Path(r)
                ctx.fill(
                    shape, with: .color(index.isMultiple(of: 2) ? Ink.active.opacity(0.63) : Ink.green.opacity(0.36)))
                ctx.stroke(shape, with: .color(Ink.blue), lineWidth: 0.8)
                if r.width > 26 && r.height > 12 {
                    ctx.draw(
                        Text("#\(c.piece.number)").font(.system(size: 10)).foregroundColor(Ink.text),
                        at: CGPoint(x: r.midX, y: r.midY))
                }
            }
        }.background(Ink.canvas, in: RoundedRectangle(cornerRadius: 7))
    }
}

extension ReviewEditor {
    private var roomPanel: some View {
        HStack(spacing: 0) {
            ZStack {
                Ink.canvas
                if let set = roomSet {
                    Canvas { ctx, size in
                        let t = PlanTransform(points: set.walls.flatMap { $0.footprint() }, size: size)
                        func path(_ pts: [Point2]) -> Path {
                            var p = Path()
                            p.addLines(pts.map(t.screen))
                            p.closeSubpath()
                            return p
                        }
                        for f in set.walls { ctx.fill(path(f.footprint()), with: .color(Ink.hint)) }
                        for r in set.rooms {
                            if !r.points.isEmpty {
                                ctx.fill(
                                    path(r.points),
                                    with: .color((r.id == roomNumber ? Ink.blue : Ink.green).opacity(0.22)))
                            }
                            let p = t.screen(r.label)
                            ctx.draw(
                                Text(r.name).font(.system(size: 12, weight: .medium)).foregroundColor(
                                    r.id == roomNumber ? Ink.blue : Ink.text), at: p)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                Picker("Level", selection: $roomLevel) {
                    Text("Choose level").tag(PartID?.none)
                    ForEach(studio.project.building?.levels ?? []) { level in Text(level.name).tag(Optional(level.id)) }
                }
                if let set = roomSet, !set.rooms.isEmpty {
                    let sum = set.rooms.reduce(0) { $0 + $1.area }
                    Readout(
                        label: "Net area",
                        value: (sum / Basis.area.factor(units)).display(3) + " " + Basis.area.symbol(units))
                    Picker("Room", selection: $roomNumber) {
                        ForEach(set.rooms) { room in Text(room.name).tag(room.id) }
                    }
                    if set.rooms.indices.contains(roomNumber) {
                        let r = set.rooms[roomNumber]
                        Readout(
                            label: "Floor",
                            value: (r.area / Basis.area.factor(units)).display(3) + " " + Basis.area.symbol(units))
                        Readout(label: "Perimeter", value: units.length(r.perimeter))
                        Separator()
                        Picker(
                            "Finish",
                            selection: Binding(
                                get: { floorFinish.name },
                                set: { n in floorFinish = Finish.library.first { $0.name == n } ?? .oakBoards })
                        ) {
                            ForEach(Finish.library, id: \.name) { f in Text(f.name).tag(f.name) }
                        }
                        LengthField("Thickness", $thickness, units)
                        Button("Create finish floor") {
                            do {
                                let f = try r.floor(level: set.level, thickness: thickness, finish: floorFinish)
                                studio.putComponents([f], level: set.level)
                            } catch { reportError = error.localizedDescription }
                        }.disabled(r.points.isEmpty || thickness <= 0 || studio.busy)
                        if r.points.isEmpty { Text("Multiple boundaries. Area only.").foregroundStyle(Ink.amber) }
                    }
                } else {
                    Text("No closed rooms found.").foregroundStyle(Ink.hint)
                }
                Spacer()
                Text(
                    "Uses visible axis-aligned walls on one level. Wall openings count as closed. Gaps between walls stay open. Perimeters include door spans. New floors are independent profile snapshots."
                )
                .font(.system(size: 11)).fixedSize(horizontal: false, vertical: true).foregroundStyle(Ink.hint)
            }.padding(18).frame(width: 282)
        }
        .onAppear { roomLevel = studio.project.building?.levels.first?.id }
        .task(id: roomLevel) {
            roomSet = nil
            roomNumber = 0
            reportError = nil
            let project = studio.project
            guard let scene = studio.scene, let level = project.building?.levels.first(where: { $0.id == roomLevel })
            else { return }
            do {
                let value = try await Task.detached { try Enclosures(project, scene: scene, level: level) }.value
                try Task.checkCancellation()
                roomSet = value
            } catch { if !Task.isCancelled { reportError = error.localizedDescription } }
        }
    }
}
