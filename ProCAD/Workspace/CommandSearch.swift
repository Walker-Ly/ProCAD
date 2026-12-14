import SwiftUI

/// A searchable entry point into the same command handlers as the workspace.
struct CommandSearch: View {
    @ObservedObject var studio: Studio
    @State private var query = ""
    @State private var position = 0
    @FocusState private var focus: Bool

    private struct Command: Identifiable {
        var title: String
        var detail: String
        var icon: String
        var perform: @MainActor (Studio) -> Void
        var id: String { title }
    }

    private var choices: [Command] {
        var list = [
            Command(title: "New project", detail: "Choose a project template", icon: "square.grid.2x2") { _ in
                TemplateChooser.shared.show()
            },
            Command(title: "New blueprint", detail: "Blank 2D plan and live 3D model", icon: "square.split.2x1") { _ in
                ProDocument.present(.blueprint())
            },
            Command(title: "Live 2D + 3D", detail: "Split the drawing and 3D viewport", icon: "rectangle.split.2x1") {
                $0.togglePlan()
            },
            Command(title: "ProCAD Field Guide", detail: "First steps, examples and shortcuts", icon: "book") {
                $0.editor = .guide
            },
            Command(
                title: "Examples", detail: "Browse editable example projects and floor plans", icon: "square.grid.2x2"
            ) { _ in Welcome.shared.showExamples() },
            Command(
                title: "Compare finishes", detail: "Interiors · material visualizer, samples and A/B photos",
                icon: "paintpalette"
            ) { $0.editor = .lookbook },
            Command(
                title: "Import construction plan", detail: "Build · DXF, PDF or image to editable walls", icon: "map"
            ) { $0.importPlan() },
            Command(
                title: "Cabinet run", detail: "Interiors · lower or upper casework, doors, pulls and counters",
                icon: "cabinet"
            ) {
                $0.mode = .interiors
                $0.editor = .cabinetry
            },
            Command(
                title: "Room areas & flooring", detail: "Review · clear areas and perimeters of closed walls",
                icon: "square.dashed"
            ) { $0.editor = .review(.rooms) },
            Command(
                title: "Quantity takeoff", detail: "Review · materials, USD rates, allowances and CSV",
                icon: "list.bullet.rectangle"
            ) { $0.editor = .takeoff },
            Command(
                title: "Cut planner", detail: "Review · sheet layout, linear stock, waste, kerf and trim",
                icon: "scissors"
            ) { $0.editor = .review(.cuts) },
            Command(
                title: "Check interferences", detail: "Review · overlapping components and isolation",
                icon: "square.on.square"
            ) { $0.editor = .review(.coordination) },
            Command(
                title: "Opening schedule", detail: "Review · door and window dimensions by level",
                icon: "door.left.hand.open"
            ) { $0.editor = .review(.schedule) },
            Command(
                title: "2D drawings and blueprints", detail: "Plans, sections, elevations and annotations",
                icon: "pencil.and.ruler"
            ) {
                $0.mode = .drawings
            },
            Command(title: "Replay Skyline", detail: "Launch animation and blueprint reveal", icon: "play.rectangle") {
                $0.replaySkyline()
            },
            Command(
                title: "Publish drawings", detail: "Blueprint set · scaled PDF, PNG or 1:1 DXF outlines",
                icon: "doc.richtext"
            ) {
                $0.editor = .sheet
            },
            Command(
                title: "Levels & units", detail: "Build · elevations, visibility, millimeters, feet and inches",
                icon: "square.stack.3d.up"
            ) {
                $0.mode = .build
                $0.editor = .levels
            },
            Command(title: "Draw sketch", detail: "Design · XY profile, snapping and constraints", icon: "pencil") {
                $0.mode = .design
                $0.editor = .sketch(Feature(name: "Sketch extrusion", operation: .extrude))
            },
            Command(
                title: "Import CAD part", detail: "Exchange · one vertical STEP or STL prism",
                icon: "square.and.arrow.down"
            ) { $0.importCAD() },
            Command(title: "Measure", detail: "Viewport · pick two vertices", icon: "ruler") { $0.setMeasure(true) },
            Command(
                title: "Toggle section", detail: "Viewport · horizontal cut through visible bodies",
                icon: "square.3.layers.3d"
            ) { $0.settings.section = $0.settings.section == nil ? $0.bounds.center.z : nil },
            Command(title: "Fit model", detail: "Viewport · frame all visible parts", icon: "scope") { $0.fit() },
            Command(
                title: "Presentation camera", detail: "Viewport · studio perspective without the grid", icon: "camera"
            ) { $0.settings = .presentation(bounds: $0.bounds, aspect: $0.aspect) },
            Command(
                title: "Recover model", detail: "Folio · reopen a checkpoint from an interrupted session",
                icon: "clock.arrow.circlepath"
            ) { $0.editor = .recovery },
        ]
        if studio.device == nil || studio.project.visibleCount == 0 {
            list.removeFirst()
        } else {
            list.append(
                Command(title: "Capture photo", detail: "ProVision · export a PNG", icon: "camera") {
                    $0.editor = .photo
                })
            list.append(
                Command(
                    title: "Export CAD", detail: "Exchange · IFC4, STL, OBJ or faceted STEP",
                    icon: "square.and.arrow.up"
                ) { $0.editor = .export })
        }
        if let selected = studio.selected {
            list.insert(
                Command(
                    title: "Edit material", detail: selected.name + " · color, finish and texture", icon: "paintpalette"
                ) { $0.editor = .material }, at: 0)
            if selected.operation == .wall {
                list.insert(
                    Command(
                        title: "Edit wall openings", detail: selected.name + " · doors and windows",
                        icon: "door.left.hand.open"
                    ) { $0.editor = .openings(selected) }, at: 0)
            }
            if selected.operation == .block && selected.component == nil && studio.body?.orthogonal == 1 {
                list.insert(
                    Command(
                        title: "Circular bore", detail: selected.name + " · blind or through hole",
                        icon: "circle.dashed"
                    ) { $0.editor = .bore(selected) }, at: 0)
            }
        }
        for type in TallyKind.allCases {
            list.append(
                Command(title: type.title, detail: "2D takeoff · measure a drawing", icon: type.icon) { model in
                    model.requestedTrace = type
                    model.mode = .drawings
                })
        }
        for tool in [SiteTool.roof, .skin, .infill, .row, .fixture, .pergola] {
            list.append(
                Command(
                    title: tool.rawValue, detail: "Architectural assemblies · cladding, plants or furnishings",
                    icon: tool.icon
                ) { $0.editor = .site(tool) })
        }
        for c in Category.allCases {
            list.append(
                Command(
                    title: "Place " + c.rawValue,
                    detail: "Construction component · plan placement and exact dimensions", icon: c.icon
                ) {
                    $0.mode = .workspace(for: c)
                    $0.construction(c, array: c == .joist || c == .stud)
                })
        }
        for op in Operation.allCases where op.constructionKind == nil {
            list.append(
                Command(
                    title: op.title,
                    detail: "Design · " + (op.isBoolean ? "combine compatible solids" : "parametric modeling"),
                    icon: op.icon
                ) {
                    $0.mode = .design
                    $0.create(op)
                })
        }
        if studio.canWalk {
            list.insert(
                Command(
                    title: "Client walkthrough",
                    detail: "Walk the floor plan, swap materials and compare finish prices", icon: "figure.walk"
                ) { $0.beginWalk() }, at: 0)
        }
        let words = query.split(whereSeparator: \.isWhitespace)
        return list.filter { c in
            words.allSatisfy { (c.title + " " + c.detail).localizedCaseInsensitiveContains(String($0)) }
        }
    }
    private func run(_ c: Command) {
        studio.afterDismiss = c.perform
        studio.editor = nil
    }
    var body: some View {
        let commands = choices
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(Ink.hint)
                TextField("Search tools and workflows", text: $query).focused($focus)
                    .font(.system(size: 17)).textFieldStyle(.plain)
                    .onSubmit { if commands.indices.contains(position) { run(commands[position]) } }
                    .onChange(of: query) { _, _ in position = 0 }
                Button("Close") { studio.editor = nil }.keyboardShortcut(.cancelAction)
            }.padding(18)
            Separator()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if commands.isEmpty { Text("No matching commands").foregroundStyle(Ink.hint).padding(20) }
                        ForEach(Array(commands.enumerated()), id: \.element.id) { i, c in
                            Button {
                                run(c)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: c.icon).font(.system(size: 15)).foregroundStyle(Ink.blue).frame(
                                        width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(c.title).fontWeight(.medium)
                                        Text(c.detail).font(.system(size: 11)).foregroundStyle(Ink.hint)
                                    }
                                    Spacer()
                                    if i == position { Image(systemName: "return").foregroundStyle(Ink.hint) }
                                }.padding(.horizontal, 10).frame(height: 46).contentShape(Rectangle())
                                    .background(
                                        i == position ? Ink.active.opacity(0.32) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            }.buttonStyle(.plain).id(i)
                        }
                    }.padding(8)
                }.onChange(of: position) { _, i in proxy.scrollTo(i) }
            }
            Separator()
            Text("Drag to orbit    ·    Shift-drag to pan    ·    F to fit    ·    M to measure")
                .font(.system(size: 11)).foregroundStyle(Ink.hint).padding(12)
        }.frame(width: 565, height: 484)
            .onAppear { focus = true }
            .onKeyPress(.downArrow) {
                position = min(max(0, commands.count - 1), position + 1)
                return .handled
            }
            .onKeyPress(.upArrow) {
                position = max(0, position - 1)
                return .handled
            }
    }
}
