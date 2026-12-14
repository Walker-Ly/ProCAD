import SwiftUI
import simd

struct PaperInspector: View {
    @ObservedObject var draft: DraftingSession
    @ObservedObject var studio: Studio
    @State private var x = 0.0
    @State private var y = 0.0
    @State private var showPoints = false
    @State private var titleOpen = false
    @State private var marksOpen = false
    @State private var roomsOpen = false
    private var units: DrawingUnits { studio.project.units }
    private func page<T>(_ key: WritableKeyPath<DrawingPage, T>) -> Binding<T> {
        Binding(get: { draft.page[keyPath: key] }, set: { v in draft.updatePage { $0[keyPath: key] = v } })
    }
    private func book<T>(_ key: WritableKeyPath<DrawingBook, T>) -> Binding<T> {
        Binding(
            get: { draft.book[keyPath: key] },
            set: { v in
                var value = draft.book
                value[keyPath: key] = v
                draft.applyBook(value, label: "Edit sheet set")
            })
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SectionTag(draft.tool == .select ? "Drawing" : draft.tool.title)
                Spacer()
                if draft.tool != .select || draft.chosen != nil {
                    Glyph(icon: "xmark", tip: "Finish tool  Esc", size: 22, action: draft.cancel)
                }
            }.padding(.horizontal, 14).frame(height: 42)
            Separator()
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if draft.tool != .select && draft.tool != .pan {
                        controls
                        Separator()
                    }
                    if let item = draft.selectedItem {
                        TallyEdit(draft: draft, item: item, units: units).id(item.id)
                        Separator()
                    } else if let selected = draft.selected {
                        edit(selected)
                        Separator()
                    } else if draft.tool == .select, let f = studio.selected {
                        let furniture = studio.project.fixtureGroup(f) != nil
                        Text(
                            furniture
                                ? studio.project.groups.first(where: { $0.id == f.group })?.name ?? f.name : f.name
                        ).font(.headline)
                        if f.mount != nil {
                            Button("Edit wall openings…", action: draft.editSelected)
                            if f.component?.category == .doorLeaf {
                                Button("Reverse swing") {
                                    var part = f
                                    part.mount?.angle = -(f.mount?.angle ?? 90)
                                    studio.edit(part, label: "Reverse swing")
                                }
                                Button("Switch hinge") {
                                    var part = f
                                    part.mount?.hingeAtStart.toggle()
                                    studio.edit(part, label: "Switch hinge")
                                }
                            }
                        } else if draft.kind.plan && !f.operation.isBoolean && (f.component != nil || furniture)
                            && f.grade == nil
                        {
                            HStack {
                                Button("Move") { draft.activate(.move(f.id)) }
                                Button("Rotate 90°", action: draft.turnSelected)
                            }
                            if !furniture { Button("Edit in model…", action: draft.editSelected) }
                        } else {
                            Button("Edit in model…", action: draft.editSelected)
                        }
                        if f.operation == .wall { Button("Doors & windows…") { studio.editor = .openings(f) } }
                        Button("Material…") { studio.editor = .material }
                        Button(
                            f.mount == nil ? (furniture ? "Delete furniture" : "Delete component") : "Remove opening",
                            role: .destructive, action: studio.remove)
                        Separator()
                    }
                    if !draft.page.items.isEmpty {
                        TallySchedule(draft: draft, units: units)
                        Separator()
                    }
                    SectionTag("Sheet")
                    Picker("Style", selection: book(\.style)) {
                        ForEach(SheetStyle.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Paper", selection: book(\.paper)) {
                        ForEach(PaperSize.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Scale", selection: page(\.scale)) {
                        ForEach([0.0] + PaperLayout.scales(units), id: \.self) { s in
                            Text(PaperLayout.label(s, units: units)).tag(s)
                        }
                    }
                    if draft.plate?.layout.fits == false {
                        Text("Scale exceeds the page. Change paper or fit the view.").foregroundStyle(Ink.amber)
                    }
                    if draft.kind.hasCut {
                        LengthField(
                            draft.kind.axis,
                            Binding(
                                get: { draft.page.cut }, set: { v in if v.isFinite { draft.updatePage { $0.cut = v } } }
                            ), units)
                        if draft.kind == .sectionA || draft.kind == .sectionB {
                            Button("Cut through model center") {
                                draft.updatePage {
                                    $0.cut = draft.kind == .sectionA ? studio.bounds.center.y : studio.bounds.center.x
                                }
                            }
                        }
                    }
                    if let model = draft.linework {
                        Readout(label: "Model features", value: String(model.count))
                        if model.curved > 0 {
                            Text("Curves use chordal outlines.").foregroundStyle(Ink.hint).font(.system(size: 11))
                        }
                    }
                    Separator()
                    SectionTag("Linework")
                    if let ref = studio.project.tracing, draft.kind.plan {
                        Toggle(
                            "Plan reference",
                            isOn: Binding(
                                get: { !draft.page.hidden.contains(.underlay) },
                                set: { enabled in
                                    draft.updatePage { p in
                                        p.hidden.removeAll { $0 == .underlay }
                                        if !enabled { p.hidden.append(.underlay) }
                                    }
                                }))
                        if !draft.page.hidden.contains(.underlay) {
                            Text(ref.name + " · page " + String(ref.page)).lineLimit(1)
                            Slider(
                                value: Binding(
                                    get: { ref.opacity },
                                    set: { alpha in
                                        var p = studio.project
                                        p.tracing?.opacity = alpha
                                        studio.restyle(p, label: "Reference opacity")
                                    }), in: 0.05...1, step: 0.05)
                        }
                    }
                    Toggle("Visible bodies only", isOn: page(\.visibleOnly))
                    Toggle("Dimensions", isOn: page(\.showDimensions))
                    Toggle("Section & finish hatching", isOn: page(\.showHatch))
                    if draft.kind == .floor || draft.kind == .interiors {
                        Toggle("Opening tags", isOn: page(\.showTags))
                        Toggle("Assumed door swings", isOn: page(\.showSwings))
                        Toggle("Room areas", isOn: page(\.showRooms))
                        if draft.page.showRooms, let rooms = draft.linework?.rooms, !rooms.isEmpty,
                            let level = draft.level
                        {
                            DisclosureGroup("Room names", isExpanded: $roomsOpen) {
                                ForEach(rooms) { room in
                                    HStack {
                                        TextField(
                                            room.name,
                                            text: Binding(
                                                get: {
                                                    draft.book.tag(for: room, level: level.id)?.name ?? ""
                                                },
                                                set: { v in
                                                    var book = draft.book
                                                    book.label(room, on: level.id, name: v)
                                                    draft.applyBook(book, label: "Name room")
                                                })
                                        ).textFieldStyle(.roundedBorder)
                                        Glyph(
                                            icon: "scope", tip: "Place label in room",
                                            active: draft.roomLocation == room.id, size: 24
                                        ) {
                                            draft.cancel()
                                            draft.roomLocation = room.id
                                        }.disabled(room.points.isEmpty)
                                    }
                                }
                            }
                        }
                        if draft.page.showRooms, studio.project.visibleCount > 0,
                            let warning = draft.linework?.roomWarning
                        {
                            Text("Room tags unavailable. " + warning).font(.callout).foregroundStyle(Ink.amber)
                        }
                    }
                    if draft.kind == .roof { Toggle("Pitch labels", isOn: page(\.showTags)) }
                    if draft.kind == .grading { Toggle("Spot heights", isOn: page(\.showTags)) }
                    HStack {
                        Text("Weight")
                        Slider(value: book(\.weight), in: 0.5...2.0, step: 0.1)
                        Text(draft.book.weight.display(1) + "×").monospacedDigit().frame(width: 35)
                    }
                    Separator()
                    DisclosureGroup("Title block", isExpanded: $titleOpen) {
                        VStack(spacing: 8) {
                            entry("Sheet ID", page(\.number))
                            entry("View note", page(\.subtitle))
                            entry("Client", book(\.client))
                            entry("Project no.", book(\.job))
                            entry("Drawn by", book(\.author))
                            entry("Issue", book(\.issue))
                            entry("Revision", book(\.revision))
                        }.padding(.top, 7)
                    }
                    DisclosureGroup("Annotations (\(draft.page.annotations.count))", isExpanded: $marksOpen) {
                        ForEach(draft.page.annotations.reversed()) { item in
                            Button {
                                draft.cancel()
                                draft.chosen = item.id
                            } label: {
                                HStack {
                                    Image(systemName: item.kind.symbol)
                                    Text(item.text.isEmpty ? item.kind.rawValue : item.text).lineLimit(1)
                                    Spacer()
                                    if item.points(studio.project).2 {
                                        Image(systemName: "exclamationmark.triangle").foregroundStyle(Ink.amber)
                                    }
                                }.contentShape(Rectangle()).padding(.vertical, 4)
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(14)
            }
        }.controlSize(.small).background(Ink.panel)
    }
    private func entry(_ label: String, _ binding: Binding<String>) -> some View {
        HStack {
            Text(label).foregroundStyle(Ink.hint).frame(width: 72, alignment: .leading)
            TextField(label, text: binding).textFieldStyle(.roundedBorder)
        }
    }
    @ViewBuilder private var controls: some View {
        if let type = draft.tool.measurement {
            TallyControls(draft: draft, kind: type, units: units)
        }
        if let type = draft.tool.mark {
            Picker("Tool", selection: Binding(get: { type }, set: { draft.activate(.mark($0)) })) {
                ForEach(DraftMark.Kind.allCases) { mark in Text(mark.rawValue).tag(mark) }
            }
            if type.needsText {
                TextField("Annotation text", text: $draft.literal, axis: .vertical).textFieldStyle(.roundedBorder)
                    .lineLimit(1...3)
            }
            if type.dimension {
                ScalarField(title: "Offset", value: draft.offset, suffix: "pt") {
                    draft.offset = min(240, max(-240, $0))
                }
            }
            if type == .line || type == .circle || type == .rectangle { Toggle("Dashed", isOn: $draft.dashed) }
        }
        if case .opening(let type) = draft.tool {
            LengthField("Width", $draft.thickness, units)
            LengthField("Height", $draft.height, units)
            if type == .window {
                LengthField("Sill", $draft.sill, units)
            } else {
                Picker("Swing", selection: $draft.swing) {
                    Text("Left of wall").tag(90.0)
                    Text("Right of wall").tag(-90.0)
                }
                Toggle("Hinge toward wall start", isOn: $draft.hingeAtStart)
            }
            Text("Click the wall at the center of the opening.").foregroundStyle(Ink.hint).fixedSize(
                horizontal: false, vertical: true)
        } else if case .move = draft.tool {
            Text("Click the new center on the plan.").foregroundStyle(Ink.hint)
        } else if draft.tool.placement {
            let plant: Bool = {
                if case .plant = draft.tool { return true }
                return false
            }()
            if case .fixture = draft.tool {
                LengthField("Width", $draft.furnitureSize.x, units)
                LengthField("Depth", $draft.furnitureSize.y, units)
                LengthField("Height", $draft.furnitureSize.z, units)
                ScalarField(title: "Rotation", value: draft.rotation, suffix: "°") { v in
                    draft.rotation = v.truncatingRemainder(dividingBy: 360)
                }
                Button("Rotate 90°   R") { draft.rotation = (draft.rotation + 90).truncatingRemainder(dividingBy: 360) }
            } else {
                LengthField(plant ? "Spread" : "Thickness", $draft.thickness, units)
                if plant || draft.tool == .wall || draft.tool == .room { LengthField("Height", $draft.height, units) }
                if draft.tool == .room { Toggle("Include fitted floor", isOn: $draft.roomFloor) }
                if draft.tool == .wall {
                    Toggle("Connected walls", isOn: $draft.continuous)
                    if !draft.pending.isEmpty { Button("End run   ↩", action: draft.endRun) }
                }
            }
            Picker(
                "Finish",
                selection: Binding(
                    get: { draft.finish.name },
                    set: { name in
                        if let f = (Finish.library + [.plaster]).first(where: { $0.name == name }) { draft.finish = f }
                    })
            ) {
                ForEach(Finish.library + [.plaster], id: \.name) { Text($0.name).tag($0.name) }
            }
            if case .surface = draft.tool {
                Text("\(draft.pending.count) corners").foregroundStyle(Ink.hint)
                HStack {
                    Button("Back") { if !draft.pending.isEmpty { draft.pending.removeLast() } }.disabled(
                        draft.pending.isEmpty)
                    Button("Close boundary", action: draft.closeSurface).disabled(draft.pending.count < 3)
                }
            }
        }
        DisclosureGroup("Enter a point", isExpanded: $showPoints) {
            LengthField("X", $x, units)
            LengthField("Y", $y, units)
            Button("Use exact point") { draft.pick(DraftPin(Point2(x, y)), precision: 1e-6) }
        }
    }
    @ViewBuilder private func edit(_ item: DraftMark) -> some View {
        HStack {
            SectionTag("Selected · " + item.kind.rawValue)
            Spacer()
            Glyph(icon: "trash", tip: "Delete annotation", size: 24, action: draft.removeMark)
        }
        if item.kind.needsText {
            TextField(
                "Text",
                text: Binding(
                    get: { draft.selected?.text ?? "" },
                    set: { v in
                        if !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            draft.changeMark { $0.text = v }
                        }
                    })
            ).textFieldStyle(.roundedBorder)
        }
        if item.kind.dimension {
            Readout(label: "Length", value: units.length(item.dimension(studio.project)))
            ScalarField(title: "Offset", value: item.offset, suffix: "pt") { v in
                draft.changeMark { $0.offset = min(240, max(-240, v)) }
            }
        }
        if item.points(studio.project).2 {
            Text("Detached from model. Reattach or delete before export.").foregroundStyle(Ink.amber)
        }
        HStack {
            Button(item.kind == .note ? "Move text" : "Move start") { draft.relocate = true }
            if item.kind != .note { Button("Move end") { draft.relocate = false } }
        }
    }
}
