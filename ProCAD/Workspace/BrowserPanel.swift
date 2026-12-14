import SwiftUI

struct BrowserPanel: View {
    @ObservedObject var studio: Studio
    @State private var search = ""
    @State private var collapsed = Set<PartID>()
    private var items: [Feature] {
        search.isEmpty
            ? studio.project.features
            : studio.project.features.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        let filtered = items
        let groups = Dictionary(grouping: filtered, by: { $0.group })
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                ForEach([false, true], id: \.self) { history in
                    Button {
                        studio.historyMode = history
                    } label: {
                        Text(history ? "History" : "Model")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(studio.historyMode == history ? Ink.text : Ink.hint)
                            .frame(maxWidth: .infinity, minHeight: 27)
                            .background(
                                RoundedRectangle(cornerRadius: 6).fill(
                                    studio.historyMode == history ? Color.white.opacity(0.105) : Color.clear))
                    }.buttonStyle(.plain)
                }
                Glyph(icon: "folder.badge.plus", tip: "Create assembly") { studio.editor = .group }
            }.padding(11)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Ink.hint)
                TextField("Find features", text: $search).textFieldStyle(.plain)
                if !search.isEmpty {
                    Button {
                        search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }.buttonStyle(.plain)
                }
            }.padding(.horizontal, 9).frame(height: 28).insetWell().padding(.horizontal, 12).padding(.bottom, 13)
            Separator()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        if studio.historyMode {
                            ForEach(Array(filtered.enumerated()), id: \.element.id) { index, feature in
                                row(feature, number: index + 1)
                            }
                        } else {
                            HStack(spacing: 7) {
                                Image(systemName: "cube.transparent").foregroundStyle(Ink.blue)
                                Text(studio.project.name).fontWeight(.semibold).lineLimit(1)
                                Spacer(minLength: 1)
                                Text("\(studio.project.features.count)").foregroundStyle(Ink.hint).monospacedDigit()
                            }.padding(.horizontal, 9).frame(height: 30)
                            ForEach(studio.project.groups) { group in
                                let members = groups[group.id] ?? []
                                if !members.isEmpty || search.isEmpty {
                                    groupRow(group, members)
                                    if !collapsed.contains(group.id) || !search.isEmpty {
                                        ForEach(members) { f in row(f, indented: true) }
                                    }
                                }
                            }
                            ForEach(groups[nil] ?? []) { f in row(f) }
                        }
                        if filtered.isEmpty {
                            Text(search.isEmpty ? "No features yet" : "No results").foregroundStyle(Ink.hint).padding(
                                .vertical, 18)
                        }
                    }.padding(.horizontal, 7).padding(.vertical, 10)
                }.onChange(of: studio.selection?.id) { _, id in
                    guard let id else { return }
                    if let group = studio.project[id]?.group { collapsed.remove(group) }
                    scroll.scrollTo(id)
                }
            }
            Separator()
            Button {
                studio.importPlan()
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "square.and.arrow.down.on.square").foregroundStyle(Ink.blue)
                    Text("Import plan").fontWeight(.medium)
                    Spacer()
                    Text("⌘I").font(.system(size: 11)).foregroundStyle(Ink.hint)
                }.padding(.horizontal, 14).frame(height: 40).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }.background(Ink.panel)
    }

    private func groupRow(_ group: Assembly, _ members: [Feature]) -> some View {
        let closed = collapsed.contains(group.id)
        let visible = members.contains(where: \.visible)
        return HStack(spacing: 5) {
            Button {
                if closed { collapsed.remove(group.id) } else { collapsed.insert(group.id) }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: closed ? "chevron.right" : "chevron.down").font(
                        .system(size: 9, weight: .semibold)
                    ).frame(width: 9)
                    Image(systemName: "folder.fill").foregroundStyle(Ink.hint)
                    Text(group.name).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 1)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button {
                var value = studio.project
                for i in value.features.indices where value.features[i].group == group.id {
                    value.features[i].visible = !visible
                }
                studio.restyle(value, label: visible ? "Hide assembly" : "Show assembly")
            } label: {
                Image(systemName: visible ? "eye" : "eye.slash").frame(width: 20, height: 24).foregroundStyle(Ink.hint)
            }
            .buttonStyle(.plain).help("Toggle assembly")
        }.padding(.leading, 8).padding(.trailing, 6).frame(height: 28)
    }
    private func row(_ f: Feature, indented: Bool = false, number: Int? = nil) -> some View {
        let active = studio.selection?.id == f.id
        return HStack(spacing: 3) {
            Button {
                studio.selection = Selection(id: f.id)
            } label: {
                HStack(spacing: 7) {
                    if let number {
                        Text("\(number)").font(.system(size: 10, design: .monospaced)).foregroundStyle(Ink.hint).frame(
                            width: 18)
                    }
                    if number == nil {
                        RoundedRectangle(cornerRadius: 3).fill(f.finish.swatch).frame(width: 9, height: 9)
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(0.16)))
                    }
                    Image(systemName: f.component?.category.icon ?? f.operation.icon).foregroundStyle(
                        active ? Ink.blue : Ink.hint
                    ).frame(width: 15)
                    Text(number == nil ? f.name : f.operation.title + " · " + f.name).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).opacity(f.visible ? 1 : 0.5)
            Button {
                studio.appearance(f.id, label: f.visible ? "Hide body" : "Show body") { $0.visible.toggle() }
            } label: {
                Image(systemName: f.visible ? "eye" : "eye.slash").font(.system(size: 11)).frame(width: 20, height: 25)
                    .foregroundStyle(f.visible ? Ink.hint.opacity(0.65) : Ink.amber)
            }.buttonStyle(.plain).help(f.visible ? "Hide \(f.name)" : "Show \(f.name)")
        }
        .padding(.leading, indented ? 29 : 9).padding(.trailing, 6).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(active ? Ink.active.opacity(0.34) : Color.clear))
        .contextMenu {
            Button("Frame body") {
                studio.selection = Selection(id: f.id)
                studio.fit(only: f.id)
            }
            if f.component != nil && !f.operation.usesSketch {
                Button("Edit component") {
                    studio.selection = Selection(id: f.id)
                    studio.editor = .component(f, false)
                }
                if f.operation == .wall {
                    Button("Edit openings") {
                        studio.selection = Selection(id: f.id)
                        studio.editor = .openings(f)
                    }
                }
            }
            Button("Edit sketch") {
                studio.selection = Selection(id: f.id)
                studio.editSketch()
            }.disabled(!f.operation.usesSketch)
            Button("Duplicate") {
                studio.selection = Selection(id: f.id)
                studio.duplicate()
            }.disabled(f.operation.isBoolean)
            Menu("Move to assembly") {
                Button("Top level") { studio.appearance(f.id, label: "Move body") { $0.group = nil } }
                ForEach(studio.project.groups) { group in
                    Button(group.name) { studio.appearance(f.id, label: "Move body") { $0.group = group.id } }
                }
            }
            Divider()
            Button("Delete", role: .destructive) {
                studio.selection = Selection(id: f.id)
                studio.remove()
            }
        }
        .id(f.id)
        .help(f.name + " · " + f.operation.title)
    }
}
