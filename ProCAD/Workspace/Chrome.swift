import SwiftUI

struct TitleStrip: View {
    @ObservedObject var studio: Studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        GeometryReader { geometry in
            HStack(spacing: 5) {
                Color.clear.frame(width: 73)
                Button(action: studio.replaySkyline) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 29, height: 29)
                }.buttonStyle(.plain).accessibilityLabel("Replay Skyline")
                    .help(reduceMotion ? "Skyline is off while Reduce Motion is on" : "Replay Skyline")
                    .disabled(reduceMotion)
                Text("ProCAD").font(.system(size: 15, weight: .semibold)).tracking(-0.25)
                Separator(vertical: true).frame(height: 16).padding(.horizontal, 10)
                Glyph(icon: "doc.badge.plus", tip: "New project…", action: TemplateChooser.shared.show)
                Glyph(icon: "square.split.2x1", tip: "New blueprint  ⌥⌘N") { ProDocument.present(.blueprint()) }
                Glyph(icon: "folder", tip: "Open model  ⌘O") { NSDocumentController.shared.openDocument(nil) }
                Glyph(icon: "square.and.arrow.down", tip: "Save model  ⌘S") { studio.document?.save(nil) }
                Separator(vertical: true).frame(height: 16).padding(.horizontal, 6)
                Glyph(icon: "arrow.uturn.backward", tip: "Undo  ⌘Z") { studio.undoManager?.undo() }.disabled(
                    studio.undoManager?.canUndo != true || studio.busy)
                Glyph(icon: "arrow.uturn.forward", tip: "Redo  ⇧⌘Z") { studio.undoManager?.redo() }.disabled(
                    studio.undoManager?.canRedo != true || studio.busy)
                Separator(vertical: true).frame(height: 16).padding(.horizontal, 6)
                if geometry.size.width >= 1280 {
                    HStack(spacing: 2) {
                        ForEach(WorkspaceMode.allCases, id: \.self) { mode in
                            let selected = studio.mode == mode
                            Button {
                                studio.mode = mode
                            } label: {
                                Text(mode.rawValue).font(.system(size: 11.6, weight: selected ? .semibold : .medium))
                                    .foregroundStyle(selected ? Color.white : Ink.text)
                                    .padding(.horizontal, geometry.size.width > 1400 ? 11 : 8)
                                    .frame(height: 25).contentShape(Rectangle())
                                    .background(
                                        selected ? Ink.active : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }.padding(3).insetWell().fixedSize().accessibilityLabel("Workspace")
                } else {
                    Picker("Workspace", selection: $studio.mode) {
                        ForEach(WorkspaceMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }.labelsHidden().frame(width: 115).help("Choose workspace")
                }
                Spacer(minLength: 6)
                HStack(spacing: 7) {
                    Image(systemName: "cube.transparent").foregroundStyle(Ink.hint)
                    Text(studio.title).lineLimit(1).truncationMode(.middle).font(.system(size: 13, weight: .medium))
                    if studio.document?.isDocumentEdited == true {
                        Circle().fill(Ink.hint).frame(width: 5, height: 5).help("Edited")
                    }
                }.allowsHitTesting(false)
                Spacer(minLength: 6)
                if studio.canWalk {
                    ToolButton(tip: "Client walkthrough  ⇧⌘T", action: studio.beginWalk) {
                        Label("Walk", systemImage: "figure.walk").font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Ink.blue)
                            .padding(.horizontal, 8).frame(height: 29).background(
                                Ink.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 7))
                    }
                }
                Glyph(icon: "magnifyingglass", tip: "Search commands  ⌘K") { studio.editor = .commands }.disabled(
                    studio.busy)
                Glyph(icon: "sidebar.left", tip: "Toggle browser", active: studio.showBrowser) {
                    studio.showBrowser.toggle()
                }
                Glyph(icon: "sidebar.right", tip: "Toggle inspector", active: studio.showInspector) {
                    studio.showInspector.toggle()
                }
                Separator(vertical: true).frame(height: 16).padding(.horizontal, 6)
                if geometry.size.width >= 1400 || (1135..<1280).contains(geometry.size.width) {
                    ToolButton(tip: "Capture a photo  ⇧⌘P", action: { studio.editor = .photo }) {
                        Label("Photo", systemImage: "camera").padding(.horizontal, 8).frame(height: 29).fixedSize()
                    }.disabled(studio.project.visibleCount == 0 || studio.device == nil)
                } else {
                    Glyph(icon: "camera", tip: "Capture a photo  ⇧⌘P") { studio.editor = .photo }
                        .disabled(studio.project.visibleCount == 0 || studio.device == nil)
                }
                Button {
                    studio.editor = studio.mode == .drawings ? .sheet : .export
                } label: {
                    Label(studio.mode == .drawings ? "Publish" : "Export", systemImage: "square.and.arrow.up").font(
                        .system(size: 12, weight: .semibold)
                    )
                    .padding(.horizontal, 14).frame(height: 29).background(
                        Ink.active, in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain).fixedSize().disabled(studio.project.visibleCount == 0 && studio.mode != .drawings)
                .help(studio.mode == .drawings ? "Publish drawings  ⌘P" : "Export geometry  ⌘E")
            }
            .padding(.trailing, 14).frame(height: 48).background(DragBar()).background(Ink.panel)
        }.frame(height: 48)
    }
}

/// Small drafting glyphs use the same axonometric axes as the modeling tools.
struct DraftIcon: View {
    var name: String
    var body: some View {
        Canvas { ctx, size in
            ctx.scaleBy(x: size.width / 28, y: size.height / 28)
            let line = Ink.text
            let blue = Ink.blue
            let shade = Ink.blue.opacity(0.22)
            func draw(_ pts: [CGPoint], _ color: Color, fill: Color? = nil, closed: Bool = false) {
                var path = Path()
                path.addLines(pts)
                if closed { path.closeSubpath() }
                if let fill { ctx.fill(path, with: .color(fill)) }
                ctx.stroke(
                    path, with: .color(color), style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round))
            }
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
            func oval(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color, fill: Color? = nil) {
                let path = Path(ellipseIn: CGRect(x: x, y: y, width: w, height: h))
                if let fill { ctx.fill(path, with: .color(fill)) }
                ctx.stroke(path, with: .color(color), lineWidth: 1.4)
            }
            func box(
                _ n: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, _ c: Color, fill: Color? = nil
            ) {
                let path = Path(roundedRect: CGRect(x: n, y: y, width: w, height: h), cornerRadius: r)
                if let fill { ctx.fill(path, with: .color(fill)) }
                ctx.stroke(path, with: .color(c), lineWidth: 1.4)
            }
            switch name {
            case "Sketch":
                draw([point(3, 22), point(10, 6), point(22, 14), point(3, 22)], line)
                for (x, y) in [(3, 22), (10, 6), (22, 14)] {
                    box(CGFloat(x - 2), CGFloat(y - 2), 4, 4, 0.5, blue, fill: Ink.bar)
                }
                draw([point(13, 22), point(23, 22), point(23, 19)], blue)
            case "Cylinder":
                var path = Path()
                path.move(to: point(5, 7))
                path.addLine(to: point(5, 20))
                path.addCurve(to: point(23, 20), control1: point(5, 26), control2: point(23, 26))
                path.addLine(to: point(23, 7))
                ctx.stroke(path, with: .color(line), lineWidth: 1.5)
                oval(5, 3, 18, 8, blue, fill: shade)
            case "Fillet", "Chamfer":
                draw([point(3, 5), point(3, 24), point(23, 24), point(23, 15)], line)
                draw([point(3, 5), point(13, 5)], line)
                var p = Path()
                p.move(to: point(13, 5))
                if name == "Fillet" {
                    p.addQuadCurve(to: point(23, 15), control: point(23, 5))
                } else {
                    p.addLine(to: point(23, 15))
                }
                ctx.stroke(p, with: .color(blue), lineWidth: 2.5)
                draw([point(16, 2), point(26, 2), point(26, 12)], Ink.hint.opacity(0.55))
            case "Shell":
                box(3, 4, 22, 20, 3, line)
                box(7, 8, 14, 12, 1.5, blue, fill: shade)
                draw([point(3, 4), point(7, 8)], line)
                draw([point(25, 24), point(21, 20)], line)
            case "Revolve":
                oval(5, 9, 18, 14, line)
                oval(10, 9, 8, 14, blue, fill: shade)
                draw([point(14, 2), point(14, 26)], blue)
                draw([point(16, 5), point(20, 5), point(20, 2)], line)
            case "Sweep":
                var p = Path()
                p.move(to: point(3, 19))
                p.addCurve(to: point(22, 6), control1: point(5, 2), control2: point(15, 7))
                p.addLine(to: point(22, 14))
                p.addCurve(to: point(11, 20), control1: point(15, 13), control2: point(12, 13))
                ctx.stroke(p, with: .color(line), lineWidth: 1.4)
                oval(3, 16, 8, 8, blue, fill: shade)
                oval(20, 6, 5, 8, line)
            case "Combine":
                box(3, 4, 14, 14, 2, line)
                box(11, 10, 14, 14, 2, blue, fill: shade)
                box(11, 10, 6, 8, 1, blue, fill: blue.opacity(0.65))
            case "Plan":
                box(3, 3, 22, 22, 2, line)
                draw([point(3, 15), point(16, 15), point(16, 3)], blue)
                draw([point(10, 15), point(10, 25)], blue)
                draw([point(20, 13), point(25, 13)], blue)
            default:
                let loft = name == "Loft"
                let extrude = name == "Extrude"
                let w: CGFloat = loft ? 6 : 11
                let y: CGFloat = extrude ? 11 : 7
                draw(
                    [point(14, y - 5), point(14 + w, y), point(14, y + 5), point(14 - w, y)], blue, fill: shade,
                    closed: true)
                draw([point(14 - w, y), point(3, 20), point(14, 25), point(25, 20), point(14 + w, y)], line)
                draw([point(14, y + 5), point(14, 25)], line)
                if extrude {
                    draw([point(14, 12), point(14, 1), point(10, 5)], line)
                    draw([point(14, 1), point(18, 5)], line)
                }
            }
        }
    }
}
struct ToolShelf: View {
    @ObservedObject var studio: Studio
    private func tool(_ name: String, active: Bool = false, help: String? = nil, action: @escaping () -> Void)
        -> some View
    {
        ToolButton(active: active, tip: help ?? name, action: action) {
            VStack(spacing: 4) {
                if name == "Measure" {
                    Image(systemName: "ruler").font(.system(size: 21, weight: .regular)).rotationEffect(.degrees(-28))
                        .frame(width: 26, height: 26)
                } else {
                    DraftIcon(name: name).frame(width: 26, height: 26)
                }
                Text(name).font(.system(size: 11, weight: .medium))
            }.frame(minWidth: 53, maxWidth: 72, minHeight: 53)
        }
    }
    var body: some View {
        HStack(spacing: 3) {
            tool("Sketch", help: "Draw and constrain an XY profile") {
                studio.editor = .sketch(Feature(name: "Sketch extrusion", operation: .extrude))
            }
            tool("Plan", help: "Import a DXF, PDF or image plan  ⌘I") { studio.importPlan() }
            divider
            ForEach([Operation.block, .cylinder]) { op in tool(op.title) { studio.create(op) } }
            divider
            ForEach([Operation.extrude, .revolve, .loft, .sweep]) { op in tool(op.title) { studio.create(op) } }
            divider
            ForEach([Operation.fillet, .chamfer, .shell]) { op in
                tool(op.title, help: "\(op.title) the selected rectangular body or create a new one") {
                    studio.create(op)
                }
            }
            divider
            tool("Combine", help: "Union, subtract or intersect supported solids") { studio.editor = .combine(.union) }
            tool("Measure", active: studio.measuring, help: "Measure between vertices  M") {
                studio.setMeasure(!studio.measuring)
            }
            Spacer(minLength: 5)
            Menu {
                ForEach(RenderStyle.allCases) { mode in
                    Button {
                        studio.settings.style = mode
                    } label: {
                        Label(mode.rawValue, systemImage: mode.icon)
                    }
                }
            } label: {
                HStack {
                    Image(systemName: studio.settings.style.icon).foregroundStyle(Ink.blue)
                    Text(studio.settings.style.rawValue).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Ink.hint)
                }.padding(.horizontal, 11).frame(height: 31).insetWell()
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.padding(.horizontal, 13).frame(height: 68).background(Ink.bar).disabled(studio.busy)
    }
    private var divider: some View { Separator(vertical: true).frame(height: 36).padding(.horizontal, 6) }
}

struct StatusStrip: View {
    @ObservedObject var studio: Studio
    var body: some View {
        HStack(spacing: 10) {
            if studio.busy {
                ProgressView().controlSize(.mini)
            } else {
                Circle().fill(studio.problem == nil ? Ink.green : Ink.amber).frame(width: 6, height: 6)
            }
            Text(studio.status).lineLimit(1)
            if studio.canStop { Button("Stop", action: studio.stopEdit).controlSize(.mini) }
            Separator(vertical: true).frame(height: 11)
            Text("Drag to orbit   ·   Shift-drag to pan   ·   Scroll to zoom").lineLimit(1)
            Spacer(minLength: 4)
            if let scene = studio.scene {
                Text("ProCore  \(scene.elapsed.milliseconds.display(2)) ms")
                    .help(
                        "\(scene.view.rebuilt) features regenerated · \((Double(scene.view.bytes)/1_048_576).display(2)) MiB of geometry"
                    )
            }
            Separator(vertical: true).frame(height: 11)
            Text("\(studio.project.visibleCount) visible")
            Separator(vertical: true).frame(height: 11)
            Text(studio.buildMode && studio.project.units == .imperial ? "ft · in" : "mm")
        }.font(.system(size: 11)).foregroundStyle(Ink.hint).monospacedDigit().padding(.horizontal, 15).frame(height: 28)
    }
}
