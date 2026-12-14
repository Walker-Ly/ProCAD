import SwiftUI

/// In-app help routes through the same handlers as the workspace. A guide
/// action runs only after the sheet exits and may open a second sheet.
struct FieldGuide: View {
    @ObservedObject var studio: Studio
    private enum Topic: String, CaseIterable, Identifiable {
        case plans = "Import a floor plan"
        case design = "Parts & sketches"
        case interior = "Interior finishes"
        case outside = "Roof & exterior"
        case site = "Planting & grade"
        case sheets = "2D & blueprints"
        case visits = "Client walkthrough"
        case checks = "Review & exchange"
        case keys = "Shortcuts"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .plans: "map"
            case .design: "cube"
            case .interior: "paintpalette"
            case .outside: "house"
            case .site: "tree"
            case .sheets: "doc.on.doc"
            case .visits: "figure.walk"
            case .checks: "checklist"
            case .keys: "keyboard"
            }
        }
    }
    @State private var topic = Topic.plans
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "book", title: "ProCAD Field Guide",
                subtitle: "Choose a workflow or open an example in its own window.")
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Topic.allCases) { entry in
                        Button {
                            topic = entry
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: entry.icon).frame(width: 18).foregroundStyle(Ink.blue)
                                Text(entry.rawValue)
                                Spacer()
                            }.frame(height: 32).padding(.horizontal, 9)
                                .background(
                                    topic == entry ? Ink.active.opacity(0.32) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7)
                                )
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Spacer()
                }.padding(12).frame(width: 229).background(Ink.bar)
                Separator(vertical: true)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(topic.rawValue).font(.system(size: 23, weight: .semibold))
                        bodyText
                    }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
                }.id(topic)
            }.frame(height: 399)
            Separator()
            HStack(spacing: 12) {
                Button("Examples…") { use { _ in Welcome.shared.showExamples() } }
                Spacer()
                Button("Find a command…") { use { $0.editor = .commands } }
                Button("Done") { studio.editor = nil }.keyboardShortcut(.cancelAction).buttonStyle(.borderedProminent)
                    .tint(Ink.active)
            }.padding(16).controlSize(.large)
        }.frame(width: 826)
    }
    private func use(_ action: @escaping @MainActor (Studio) -> Void) {
        studio.afterDismiss = action
        studio.editor = nil
    }
    private func sample(_ example: @escaping @MainActor () throws -> Project) {
        use { studio in
            do { ProDocument.present(try example()) } catch { studio.problem = error.localizedDescription }
        }
    }
    private func step(_ label: String, _ body: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(Ink.text)
            Text(body).font(.system(size: 13)).foregroundStyle(Ink.hint).lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }
    @ViewBuilder private var bodyText: some View {
        switch topic {
        case .plans:
            step(
                "1   Check the scale",
                "Import DXF centerlines or a PDF or plan image. Pick a page and layer. For a scan, select two endpoints of a known length, enter its span in mm and set the scale."
            )
            step(
                "2   Review the walls",
                "Blue lines become walls. Toggle unwanted lines, trace missing ones and review candidate door gaps. The Studio example has five gaps on the A-WALL layer."
            )
            step(
                "3   Choose the result",
                "Open as 2D reference to trace the plan yourself. For a 3D model, set a height, thickness and optional slab. Enable Open in Walkthrough to enter the finished model."
            )
            HStack {
                Button("Try Studio plan…") { use { $0.samplePlan() } }
                Button("Import plan…") { use { $0.importPlan() } }
            }
        case .design:
            step(
                "Sketch a closed loop",
                "Add the corners in order, then close the loop. Click a point or edge to enter coordinates or constraints. Solve before accepting a dimensional design."
            )
            step(
                "Create a solid",
                "Use Extrude, Loft or Sweep on a simple profile. Revolve uses radius and height. Use Combine on compatible blocks or coaxial parts. An unsupported operation reports the reason and keeps the previous model."
            )
            step(
                "Inspect and revise",
                "Pick a body, face, edge or vertex. Use Measure for the 3D distance between two vertices. History shows the inputs to each operation."
            )
            Button("Open Design") { use { $0.mode = .design } }
        case .interior:
            step(
                "Place built-ins and furniture",
                "Use Cabinets to define a run, worktop, pulls and crown. Furniture creates editable seats, sofas, tables or beds. Choose Room Areas & Flooring to fill a closed rectilinear space."
            )
            step(
                "Compare finishes",
                "In Visualizer, choose A and B, a surface and an assembly. Apply swatches, or add an evenly lit sample. Drag across the render to compare it under the same camera."
            )
            step(
                "Share the selection",
                "Name a look, save it, then export a PNG or client review PDF. Switch off costs for design-only output. Apply & keep options writes the changes into the document."
            )
            Button("Open Interiors") { use { $0.mode = .interiors } }
        case .outside:
            step(
                "Roof and gables",
                "Fit roof uses the visible wall envelope. Check the span and orientation, enter the pitch per 12 units, overhang and vertical thickness, then place the panels."
            )
            step(
                "Finish the shell",
                "Add door and window openings in Build. Select the wall, then use Clad wall or Glazing in Exterior. Choose a glass type or swing the door leaf to the desired angle. Use Photoreal to see through panes."
            )
            step(
                "Review intersections",
                "Generated parts are independently editable. Recheck the roof, openings, skins, reveals and porch if their source walls change."
            )
            Button("Open Exterior") { use { $0.mode = .exterior } }
        case .site:
            step(
                "Establish the site",
                "Use Grade to enter a uniform survey grid. The CSV header is x_mm,y_mm,existing_mm,proposed_mm. Compare the two surfaces and review the contours and cut and fill report."
            )
            step(
                "Plant and pave",
                "Use Plant row for equal centers with a maximum spacing. Set bases from the survey. For irregular paths and beds choose Drawings → Landscape, click the corners and press Return."
            )
            step(
                "Check quantities",
                "Ledger uses the terrain footprint. Grade reports slope, surface area and excavation volumes. Review the field data and material allowances before procurement."
            )
            HStack {
                Button("Open Landscape") { use { $0.mode = .landscape } }
                Button("Try Hillside") { sample { try .hillside() } }
            }
        case .sheets:
            step(
                "Start a blueprint",
                "Choose New Project → Blank Blueprint in the welcome window or press ⌥⌘N. Drag a Room or click consecutive Wall endpoints. Return ends a run. Click a wall to place a Door or Window."
            )
            step(
                "Work side by side",
                "Choose furniture and press R to rotate before placing. Use Landscape for planting and paths. Drag to orbit the 3D view. Scissors cuts the model at the chosen height. ⌥⌘B switches between the live view and the sheet."
            )
            Button("New blank blueprint") { sample { .blueprint() } }
            step(
                "Trace a 2D takeoff",
                "Use Takeoff to trace a polygon (A), a run (U) or counted items (C). Press Return to finish. Select an item to set its rate, change corners or build a 3D assembly. Traces and model pricing stay separate."
            )
            Button("Try the measured Studio plan") { sample { try .studioTakeoff() } }
            step(
                "Set the drawing",
                "Pick a plan, elevation or section and adjust layers in the left column. Set the style, cut, scale and title block on the right. Trackpad scroll pans, pinch zooms and F fits the page."
            )
            step(
                "Add dimensions and notes",
                "Click both ends of a dimension. A green snap follows a model reference. Dimensions on static points stay fixed. Pick an annotation near its ends or through the inspector list to edit it."
            )
            step(
                "Publish",
                "Choose Publish. Check one or more sheets for a PDF. PNG exports the selected page. DXF writes 1:1 model edges and optional drafted geometry. Print at 100% and check the scale bar."
            )
            Button("Open Drawings") { use { $0.mode = .drawings } }
        case .visits:
            step(
                "Navigate",
                "Choose Walk. Use WASD and drag to look. Click a clear destination on the map or double-click the floor. Use the camera controls for eye height, field of view, light direction and exposure."
            )
            step(
                "Compare and price",
                "Click a surface to change B. Press Space for A. C opens the comparison and rate editor. Replace the fictional sample rates. Labor and tax are excluded. P captures views for review."
            )
            step(
                "Make a tour",
                "Save views on one floor via Views. Choose Tour to order the stops, play the route or export a silent MP4. Two-look films need identical visible geometry."
            )
            HStack {
                Button("Enter walkthrough") { use { $0.beginWalk() } }.disabled(!studio.canWalk)
                Button("Try Juniper House") { sample { try .juniper() } }
            }
        case .checks:
            step(
                "Review construction",
                "Review contains room areas, stock cuts, opening schedules, interference checks and quantity takeoffs. Check excluded shapes, partial prices and unsupported cases."
            )
            step(
                "Exchange",
                "Use IFC4 for architectural exchange, STEP for supported single-shell planar bodies, or STL and OBJ for meshes. The part importer supports a single vertical prism. Use the native document to preserve editing history."
            )
            step(
                "Save and recover",
                "Use Save or Save As for the native file. Recover Model opens an available checked recovery copy in a separate document. Recheck dimensions and coordinate assignments before construction."
            )
            HStack {
                Button("Takeoff…") { use { $0.editor = .takeoff } }
                Button("Export…") { use { $0.editor = .export } }.disabled(studio.project.visibleCount == 0)
            }
        case .keys:
            step(
                "Documents",
                "⌘N    New model      ⇧⌘N    New building      ⌘O    Open\n⌘I     Import plan      ⌘S        Save      ⌘K    Find a command"
            )
            step(
                "Workspace",
                "⇧⌘B    Drawings       ⇧⌘L    Visualizer       ⇧⌘T    Walk\n⇧⌘P    Photo             ⌘P    Publish sheets       ⌘E    Export"
            )
            step(
                "3D view",
                "F    Fit      G    Grid      M    Measure      ⌘1–7    Standard views\nShift-drag    Pan      Scroll    Zoom      Double-click    Frame part"
            )
            step(
                "Walkthrough",
                "WASD    Move      Q / E    Tilt      Shift    Faster      Space    A / B\nM    Map      H    Finishes      C    Costs      P    Photo      Esc    Stop or exit"
            )
            step(
                "Drawing board",
                "L    Line      D    Dimension      R    Box      T    Text      W    Wall\nReturn    Close boundary      Esc    Cancel      Right-drag    Pan"
            )
        }
    }
}

extension Studio {
    func samplePlan() {
        guard let url = Bundle.main.url(forResource: "Studio", withExtension: "dxf") else {
            problem = "The bundled example plan could not be found."
            return
        }
        loadPlan(url)
    }
}

extension Project {
    static func studioTakeoff() throws -> Project {
        guard let url = Bundle.main.url(forResource: "StudioTakeoff", withExtension: "procad") else {
            throw CADFailure("The example 2D takeoff could not be found.")
        }
        return try Folio.decode(Folio.read(url))
    }
}
