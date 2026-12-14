import SwiftUI

struct DrawingSpace: View {
    @ObservedObject var studio: Studio
    @StateObject private var session: DraftingSession
    init(studio: Studio) {
        self.studio = studio
        _session = StateObject(wrappedValue: DraftingSession(studio))
    }
    var body: some View {
        let key = session.request
        VStack(spacing: 0) {
            DraftShelf(draft: session, studio: studio)
            Separator()
            HStack(spacing: 0) {
                if studio.showBrowser {
                    DrawingNavigator(draft: session, studio: studio).frame(width: 198)
                    Separator(vertical: true)
                }
                if studio.splitPlan {
                    PlanSplit(draft: session, studio: studio) { board }
                } else {
                    board
                }
                if studio.showInspector {
                    Separator(vertical: true)
                    PaperInspector(draft: session, studio: studio).frame(width: 257)
                }
            }
            Separator()
            DrawingStatus(draft: session, studio: studio, pointer: session.pointer)
        }
        .onDisappear { session.preview.clear() }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange, object: studio.undoManager)
        ) { _ in
            if session.tool.placement { session.endRun() }
        }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange, object: studio.undoManager)
        ) { _ in
            if session.tool.placement { session.endRun() }
        }
        .onChange(of: studio.selection) { _, selection in
            if selection != nil && session.tool == .select { session.chosen = nil }
        }
        .onChange(of: studio.splitPlan) { _, visible in
            session.cancel()
            session.gridVisible = visible
            session.continuous = visible
            session.fit()
        }
        .onChange(of: studio.appearanceRevision) { _, _ in session.preview.clear() }
        .task(id: key) { await session.load(key) }
        .onChange(of: studio.requestedTrace, initial: true) { _, type in
            if let type {
                studio.requestedTrace = nil
                session.activate(.measure(type))
            }
        }
    }
    private var board: some View {
        ZStack {
            Ink.canvas
            DrawingViewport(draft: session, studio: studio)
            if let message = session.failure {
                Text(message).foregroundStyle(Ink.amber).padding(14).floating().padding()
            } else if session.working || session.plate == nil {
                ProgressView("Projecting visible geometry…").controlSize(.small).padding().floating()
            }
            if studio.editor == nil && studio.problem != nil {
                VStack {
                    Spacer()
                    MessageBar(studio: studio).padding(16)
                }
            }
        }.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity).clipped()
    }
}
private struct DrawingStatus: View {
    @ObservedObject var draft: DraftingSession
    @ObservedObject var studio: Studio
    @ObservedObject var pointer: DraftPointer
    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(draft.working || studio.busy ? Ink.amber : Ink.green).frame(width: 6, height: 6)
            Text(studio.busy ? "Regenerating…" : draft.hint).lineLimit(1)
            Spacer()
            let units = studio.project.units
            let point = pointer.position
            if let a = draft.pending.last {
                Text("Δ " + units.length(hypot(point.x - a.position.x, point.y - a.position.y))).foregroundStyle(
                    Ink.blue)
            }
            Text("X  " + units.length(point.x))
            Text("Y  " + units.length(point.y))
            Separator(vertical: true).frame(height: 11)
            if !draft.live { Text(draft.plate?.layout.label ?? "—").foregroundStyle(Ink.text) }
            Glyph(icon: "minus.magnifyingglass", tip: "Zoom out", size: 22) {
                draft.zoom = max(0.42, draft.zoom / 1.25)
            }
            Text((draft.zoom * 100).display(0) + "%").frame(minWidth: 39)
            Glyph(icon: "plus.magnifyingglass", tip: "Zoom in", size: 22) { draft.zoom = min(18, draft.zoom * 1.25) }
            Glyph(icon: "arrow.up.left.and.arrow.down.right", tip: "Fit sheet  F", size: 22, action: draft.fit)
        }.font(.system(size: 11)).monospacedDigit().foregroundStyle(Ink.hint).padding(.horizontal, 12).frame(height: 30)
    }
}
private struct DraftShelf: View {
    @ObservedObject var draft: DraftingSession
    @ObservedObject var studio: Studio
    private func tool(_ name: String, _ icon: String, _ choice: DraftTool) -> some View {
        ToolButton(active: draft.tool == choice, tip: name) {
            draft.activate(choice)
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 18, weight: .medium)).foregroundStyle(Ink.blue).frame(
                    height: 22)
                Text(name).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }.frame(minWidth: 44, maxWidth: 68, minHeight: 51)
        }
    }
    private func menuLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Ink.blue).frame(height: 22)
            Text(title).font(.system(size: 11, weight: .medium))
        }.frame(minWidth: 50, minHeight: 51)
    }
    private var divider: some View { Separator(vertical: true).frame(height: 32).padding(.horizontal, 4) }
    var body: some View {
        HStack(spacing: 2) {
            tool("Select", "cursorarrow", .select)
            tool("Pan", "hand.raised", .pan)
            divider
            tool("Wall", "rectangle.split.3x1", .wall)
            tool("Room", "square.dashed", .room)
            tool("Door", "door.left.hand.open", .opening(.door))
            tool("Window", "window.vertical.open", .opening(.window))
            Menu {
                ForEach(FixtureKit.Kind.allCases) { kind in
                    Button(kind.rawValue) { draft.activate(.fixture(kind)) }
                }
                Divider()
                Button("Furniture editor…") { studio.editor = .site(.fixture) }
            } label: {
                menuLabel("Furniture", "sofa")
            }.menuStyle(.borderlessButton).fixedSize()
            Menu {
                Button("Tree") { draft.activate(.plant(.tree)) }
                Button("Shrub") { draft.activate(.plant(.shrub)) }
                Divider()
                ForEach([Category.paving, .deck, .bed, .lawn]) { c in
                    Button(c.rawValue + " boundary") { draft.activate(.surface(c)) }
                }
                Button("Planting row…") { studio.editor = .site(.row) }
                Button("Site grading…") { studio.editor = .grade(nil) }
            } label: {
                menuLabel("Landscape", "tree")
            }.menuStyle(.borderlessButton).fixedSize()
            tool("Floor", "square.grid.3x3", .surface(.flooring))
            divider
            tool("Dim", "ruler", .mark(.dimension))
            Menu {
                ForEach(DraftMark.Kind.allCases) { mark in
                    Button {
                        draft.activate(.mark(mark))
                    } label: {
                        Label(mark.rawValue, systemImage: mark.symbol)
                    }
                }
            } label: {
                menuLabel("Annotate", "textformat")
            }.menuStyle(.borderlessButton).fixedSize()
            Menu {
                ForEach(TallyKind.allCases) { type in
                    Button {
                        draft.activate(.measure(type))
                    } label: {
                        Label(type.title, systemImage: type.icon)
                    }
                }
                if !draft.page.items.isEmpty {
                    Divider()
                    Button("Review measurements") {
                        draft.cancel()
                        studio.showInspector = true
                        if let first = draft.page.items.first { draft.selectItem(first) }
                    }
                    Button("Publish or export…") { studio.editor = .sheet }
                }
            } label: {
                VStack(spacing: 5) {
                    Image(systemName: "list.number").font(.system(size: 18)).foregroundStyle(Ink.green).frame(
                        height: 22)
                    Text("Takeoff").font(.system(size: 11, weight: .medium))
                }.frame(width: 46, height: 51)
                    .background(
                        draft.tool.measurement == nil ? Color.clear : Ink.active.opacity(0.32),
                        in: RoundedRectangle(cornerRadius: 6))
            }.menuStyle(.borderlessButton).fixedSize().help("Trace an area (A), run (U) or item count (C)")
            Spacer(minLength: 5)
            ToolButton(
                active: false, tip: "Switch between the full sheet and live 3D  ⌥⌘B",
                action: studio.togglePlan
            ) {
                menuLabel(
                    studio.splitPlan ? "Sheet" : "Live 3D", studio.splitPlan ? "doc.richtext" : "rectangle.split.2x1")
            }
            divider
            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 6) {
                    Toggle("Snap", isOn: $draft.snap)
                    Toggle("Ortho", isOn: $draft.ortho)
                }
                HStack(spacing: 8) {
                    Toggle("Grid", isOn: $draft.gridVisible)
                    Picker("Grid interval", selection: $draft.grid) {
                        ForEach([0.0, 1, 10, 25.4, 50, 100, 250, 304.8, 500, 1000], id: \.self) { v in
                            Text(v == 0 ? "Off" : studio.project.units.length(v)).tag(v)
                        }
                    }.labelsHidden().frame(width: 84)
                }
            }.controlSize(.small).fixedSize()
        }.padding(.horizontal, 12).frame(height: 65).background(Ink.bar).disabled(studio.busy)
    }
}

private struct DrawingNavigator: View {
    @ObservedObject var draft: DraftingSession
    @ObservedObject var studio: Studio
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionTag("Views")
                Spacer()
                Glyph(icon: "square.3.layers.3d", tip: "Levels and units") { studio.editor = .levels }
            }.padding(.horizontal, 13).frame(height: 42)
            if let levels = studio.project.building?.levels, let l = draft.level {
                Picker("Level", selection: Binding(get: { l.id }, set: draft.switchLevel)) {
                    ForEach(levels) { Text($0.name).tag($0.id) }
                }.labelsHidden().padding(.horizontal, 13).padding(.bottom, 10)
            }
            Separator()
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(DrawingKind.allCases) { kind in
                        if kind == .south || kind == .sectionA || kind == .top { Separator().padding(.vertical, 4) }
                        let active = draft.kind == kind
                        Button {
                            draft.view(kind)
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: kind.symbol).frame(width: 15).foregroundStyle(
                                    active ? Ink.blue : Ink.hint)
                                Text(kind.rawValue).lineLimit(1).minimumScaleFactor(0.8)
                                Spacer(minLength: 2)
                                if draft.book.pages.contains(where: {
                                    $0.kind == kind && (!$0.annotations.isEmpty || !$0.items.isEmpty)
                                }) {
                                    Image(systemName: "pencil").font(.system(size: 10)).foregroundStyle(Ink.hint)
                                }
                            }.padding(.horizontal, 9).frame(height: 29)
                                .background(
                                    active ? Ink.active.opacity(0.32) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Separator().padding(.vertical, 8)
                    SectionTag("Layers").padding(.horizontal, 9).padding(.bottom, 5)
                    ForEach(
                        SheetLayer.allCases.filter {
                            ($0 != .underlay || (studio.project.tracing != nil && draft.kind.plan))
                                && ($0 != .tally || !draft.page.items.isEmpty)
                        }
                    ) { layer in
                        Button {
                            draft.updatePage("Toggle " + layer.rawValue) { p in
                                if p.hidden.contains(layer) {
                                    p.hidden.removeAll { $0 == layer }
                                } else {
                                    p.hidden.append(layer)
                                }
                            }
                        } label: {
                            HStack(spacing: 9) {
                                let hidden = draft.page.hidden.contains(layer)
                                Image(systemName: hidden ? "eye.slash" : "eye").frame(width: 15).foregroundStyle(
                                    hidden ? Ink.hint : Ink.blue)
                                Text(layer.rawValue).foregroundStyle(hidden ? Ink.hint : Ink.text)
                                Spacer()
                            }.padding(.horizontal, 9).frame(height: 23).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(8)
            }
        }.background(Ink.panel)
    }
}
