import SwiftUI
import simd

struct Inspector: View {
    @ObservedObject var studio: Studio
    @State private var name = ""
    @State private var showTransform = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "slider.horizontal.3").foregroundStyle(Ink.hint)
                Text("Inspector").font(.system(size: 13, weight: .semibold))
                Spacer()
                if studio.selected != nil { Glyph(icon: "xmark", tip: "Clear selection") { studio.selection = nil } }
            }.padding(.horizontal, 15).frame(height: 47)
            Separator()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if let f = studio.selected, let b = studio.body {
                        detail(f, b)
                    } else {
                        summary
                    }
                    viewOptions
                }.padding(.bottom, 22)
            }
        }
        .background(Ink.panel)
    }
    private func group<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            SectionTag(title)
            content()
        }.padding(15).frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .bottom) { Separator() }
    }
    private var summary: some View {
        let extents = studio.bounds
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 9) {
                    Image(systemName: "cube.transparent").font(.system(size: 17)).foregroundStyle(Ink.blue)
                    Text(studio.project.name).font(.system(size: 15, weight: .semibold)).lineLimit(2)
                }
                Text("Select geometry to edit its properties.").font(.system(size: 11)).foregroundStyle(Ink.hint)
                    .fixedSize(horizontal: false, vertical: true)
            }.padding(15)
            Separator()
            group("Model") {
                Readout(label: "Assemblies", value: String(studio.project.groups.count))
                Readout(label: "Features", value: String(studio.project.features.count))
                Readout(label: "Visible bodies", value: String(studio.project.visibleCount))
                Readout(label: "Units", value: studio.buildMode ? studio.project.units.rawValue : "Millimeters")
                if studio.project.building != nil {
                    Readout(label: "Levels", value: String(studio.project.building?.levels.count ?? 0))
                }
            }
            if studio.project.visibleCount > 0 {
                group("Overall dimensions") {
                    ForEach(0..<3, id: \.self) { i in
                        HStack {
                            Text(["X", "Y", "Z"][i]).font(.system(size: 11, weight: .bold)).foregroundStyle(
                                [Color.red, Ink.green, Ink.blue][i]
                            ).frame(width: 14)
                            Readout(
                                label: ["Width", "Depth", "Height"][i],
                                value: studio.buildMode
                                    ? studio.project.units.length(extents.span[i]) : extents.span[i].display() + " mm")
                        }
                    }
                }
            }
        }
    }
    private func detail(_ f: Feature, _ body: PCBody) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: f.operation.icon).foregroundStyle(Ink.blue).font(.system(size: 16))
                TextField("Name", text: $name).font(.system(size: 14, weight: .medium)).textFieldStyle(.plain)
                    .onAppear { name = f.name }.onChange(of: f.name, initial: true) { _, value in name = value }
                    .onSubmit {
                        if !name.isEmpty {
                            studio.appearance(f.id, label: "Rename") { $0.name = name }
                        } else {
                            name = f.name
                        }
                    }
                Glyph(icon: "scope", tip: "Frame selection") { studio.fit(only: f.id) }
                Menu {
                    Button("Duplicate", action: studio.duplicate).disabled(f.operation.isBoolean)
                    Button(f.visible ? "Hide" : "Show") {
                        studio.appearance(f.id, label: "Visibility") { $0.visible.toggle() }
                    }
                    Button("Delete", role: .destructive, action: studio.remove)
                } label: {
                    Image(systemName: "ellipsis")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }.padding(.horizontal, 15).padding(.vertical, 11)
            Separator()
            provenance(body)
            if f.component != nil {
                ComponentInspector(studio: studio, part: f)
            } else if f.operation.isBoolean {
                group(f.operation.title) {
                    ForEach(f.inputs, id: \.self) { id in
                        Button {
                            studio.selection = Selection(id: id)
                        } label: {
                            Label(studio.project[id]?.name ?? "Input", systemImage: "arrow.turn.up.left")
                                .foregroundStyle(Ink.blue)
                        }.buttonStyle(.plain)
                    }
                }
            } else {
                group("Parameters") {
                    if f.operation.isBlockFamily {
                        Picker("Feature", selection: Binding(get: { f.operation }, set: { studio.changeBlock(to: $0) }))
                        {
                            ForEach([Operation.block, .fillet, .chamfer, .shell]) { kind in Text(kind.title).tag(kind) }
                        }
                        parameter(f, "Width", \.size.x)
                        parameter(f, "Depth", \.size.y)
                        if f.operation == .block && body.orthogonal == 1 {
                            Button {
                                studio.editor = .bore(f)
                            } label: {
                                Label("Circular bore…", systemImage: "circle.dashed").frame(maxWidth: .infinity)
                            }
                        }
                    } else if f.operation == .cylinder {
                        parameter(f, "Radius", \.size.x)
                    } else {
                        Readout(label: "Feature", value: f.operation.title)
                        Button {
                            studio.editSketch()
                        } label: {
                            Label("Edit profile · \(f.profile.count) points", systemImage: "pencil.and.outline").frame(
                                maxWidth: .infinity)
                        }
                    }
                    if f.operation != .revolve { parameter(f, "Height", \.size.z) }
                    if let label = f.operation.detailLabel {
                        parameter(f, label, \.parameter, f.operation == .loft ? "×" : "mm")
                    }
                    if f.operation == .loft || f.operation == .sweep {
                        parameter(f, "Offset X", \.shift.x)
                        parameter(f, "Offset Y", \.shift.y)
                    }
                }
            }
            group("Material") {
                Button {
                    studio.editor = .material
                } label: {
                    HStack(spacing: 10) {
                        Swatch(finish: f.finish).frame(width: 28, height: 28)
                        Text(f.finish.name).lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(Ink.hint)
                    }.padding(8).insetWell()
                }.buttonStyle(.plain)
            }
            if f.operation == .block || (f.operation == .cylinder && f.parameter == 0) {
                group("Lighting") {
                    Toggle(
                        "Light from underside",
                        isOn: Binding(
                            get: { f.downlight != nil },
                            set: { on in
                                studio.appearance(f.id, label: "Change light") { $0.downlight = on ? 1 : nil }
                            }))
                    if let value = f.downlight {
                        ScalarField(title: "Strength", value: value, suffix: "×") { v in
                            studio.appearance(f.id, label: "Light strength") { $0.downlight = v }
                        }
                        Text("Warm area light · 0.01 to 16×").font(.caption).foregroundStyle(Ink.hint)
                    }
                }
            }
            if !f.operation.isBoolean && f.component == nil {
                DisclosureGroup("Placement", isExpanded: $showTransform) {
                    VStack(spacing: 8) {
                        parameter(f, "Position X", \.origin.x)
                        parameter(f, "Position Y", \.origin.y)
                        parameter(f, "Position Z", \.origin.z)
                        parameter(f, "Rotation Z", \.rotation, "°")
                        parameter(f, "Scale", \.scale, "×")
                        Menu("Align center to…") {
                            Button("World origin in XY") {
                                var next = f
                                next.origin.x -= body.origin.x
                                next.origin.y -= body.origin.y
                                studio.edit(next, label: "Center body")
                            }
                            ForEach(studio.project.features.filter { $0.id != f.id && $0.visible }) { ref in
                                Menu(ref.name) {
                                    ForEach(0..<4, id: \.self) { axis in
                                        Button(["X", "Y", "Z", "XY"][axis]) {
                                            guard let other = studio.scene?.body(ref.id) else { return }
                                            var next = f
                                            let delta = other.origin.value - body.origin.value
                                            if axis == 3 {
                                                next.origin.x += delta.x
                                                next.origin.y += delta.y
                                            } else {
                                                next.origin[axis] += delta[axis]
                                            }
                                            studio.edit(next, label: "Align centers")
                                        }
                                    }
                                }
                            }
                        }.frame(maxWidth: .infinity)
                    }.padding(.top, 6)
                }.padding(15)
                Separator()
            }
            group("Solid properties") {
                if f.component != nil {
                    let units = studio.project.units
                    Readout(
                        label: "Volume",
                        value: (body.volume / Basis.volume.factor(units)).display(5) + " " + Basis.volume.symbol(units))
                    Readout(
                        label: "Surface",
                        value: (body.area / Basis.area.factor(units)).display(4) + " " + Basis.area.symbol(units))
                } else {
                    Readout(label: "Volume", value: body.volume.display(4) + " mm³")
                    Readout(label: "Surface", value: body.area.display(4) + " mm²")
                }
                Readout(label: "Faces", value: String(body.faceCount))
                Readout(label: "Edges", value: String(body.edgeCount))
            }
        }.id(f.id).disabled(studio.busy)
    }
    @ViewBuilder private func provenance(_ b: PCBody) -> some View {
        if let selection = studio.selection, selection.filter != .body {
            let i = selection.element
            group("\(selection.filter.title) \(i+1)") {
                switch selection.filter {
                case .face where i < Int(b.faceCount):
                    Readout(label: "Area", value: b.faces[i].area.display(6) + " mm²")
                case .edge where i < Int(b.edgeCount):
                    Readout(label: "Length", value: b.edges[i].length.display(6) + " mm")
                case .vertex where i < Int(b.cornerCount):
                    let point = b.corners[i].value
                    ForEach(0..<3, id: \.self) { j in
                        Readout(label: ["X", "Y", "Z"][j], value: point[j].display(6) + " mm")
                    }
                default: EmptyView()
                }
            }
        }
    }
    private func parameter(
        _ f: Feature, _ title: String, _ key: WritableKeyPath<Feature, Double>, _ suffix: String = "mm"
    ) -> some View {
        ScalarField(title: title, value: f[keyPath: key], suffix: suffix) { n in
            var next = f
            next[keyPath: key] = n
            studio.edit(next, label: "Edit \(title.lowercased())")
        }
    }
    private var viewOptions: some View {
        group("ProVision") {
            Picker("Projection", selection: $studio.settings.camera.perspective) {
                Text("Orthographic").tag(false)
                Text("Perspective").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            Picker("Lighting", selection: $studio.settings.mood) {
                ForEach(LightMood.allCases) { mood in Text(mood.rawValue).tag(mood) }
            }
            HStack {
                Text("Rotate sun").foregroundStyle(Ink.hint)
                Slider(value: $studio.settings.sunRotation, in: -180...180, step: 1)
                Text(studio.settings.sunRotation.display(0) + "°").monospacedDigit().frame(width: 38)
            }
            Picker("Background", selection: $studio.settings.backdrop) {
                ForEach(Backdrop.allCases) { b in Text(b.rawValue).tag(b) }
            }
            Toggle("Ground grid", isOn: $studio.settings.grid).toggleStyle(.switch).controlSize(.small)
            Toggle("Shadows", isOn: $studio.settings.shadows).toggleStyle(.switch).controlSize(.small)
            HStack {
                Text("Exposure").foregroundStyle(Ink.hint)
                Slider(value: $studio.settings.exposure, in: 0.35...2.5)
                Text(studio.settings.exposure.display(2)).monospacedDigit().frame(width: 32, alignment: .trailing)
            }
        }
    }
}

struct Swatch: View {
    var finish: Finish
    var body: some View {
        Circle().fill(
            LinearGradient(
                colors: [.white.opacity(0.86), finish.swatch, finish.swatch.opacity(0.75), .black.opacity(0.7)],
                startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .background(Circle().fill(finish.swatch))
        .overlay(Circle().stroke(.white.opacity(0.15)))
    }
}
