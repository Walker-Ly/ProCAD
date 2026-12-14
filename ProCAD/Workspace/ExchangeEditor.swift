import SwiftUI
import UniformTypeIdentifiers

struct ExchangeEditor: View {
    @ObservedObject var studio: Studio
    @State private var format = CADFormat.stl
    @State private var selectedOnly = false
    @State private var tolerance = 0.025
    @State private var working = false
    @State private var writer: Task<Void, Error>?
    private var targets: [Feature] {
        studio.project.features.filter { selectedOnly ? studio.selection?.id == $0.id : $0.visible }
    }
    private var curved: Bool {
        format == .step && targets.contains { studio.scene?.body($0.id)?.planar == 0 }
    }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "square.and.arrow.up", title: "Export geometry",
                subtitle: "Export the complete solids, independent of viewport sections.")
            VStack(alignment: .leading, spacing: 15) {
                Picker("Format", selection: $format) {
                    ForEach(CADFormat.allCases) { f in Text(f.title).tag(f) }
                }
                Picker("Include", selection: $selectedOnly) {
                    Text("Visible bodies").tag(false)
                    Text("Selection").tag(true).disabled(studio.selection == nil)
                }.pickerStyle(.segmented)
                if format.usesChords {
                    ScalarField(title: "Arc chord tolerance", value: tolerance) { tolerance = $0 }
                }
                Text(format.notes).foregroundStyle(Ink.hint).fixedSize(horizontal: false, vertical: true)
                if curved { Text("Choose a planar body or a mesh format.").foregroundStyle(Ink.amber) }
            }.padding(19).disabled(working)
            if format == .ifc, let writer { Button("Stop export") { writer.cancel() }.padding(.bottom, 10) }
            EditorActions(
                studio: studio, primary: "Export \(targets.count) \(targets.count == 1 ? "body" : "bodies")…",
                enabled: !curved && !targets.isEmpty && (!format.usesChords || tolerance > 0), progress: working,
                action: save)
        }.frame(width: 470).interactiveDismissDisabled(working)
            .onAppear { if studio.project.building != nil { format = .ifc } }
            .onDisappear { writer?.cancel() }
    }
    private func save() {
        guard let scene = studio.scene else { return }
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension: format.ext) { panel.allowedContentTypes = [type] }
        panel.nameFieldStringValue =
            (selectedOnly ? studio.selected?.name ?? studio.title : studio.title) + "." + format.ext
        guard panel.runModal() == .OK, let url = panel.url else { return }
        working = true
        let kind = format
        let ids = Set(targets.map(\.id))
        let error = tolerance
        let snapshot = studio.project
        let export = Task.detached(priority: .userInitiated) {
            let bytes = try scene.export(kind, ids: ids, tolerance: error, project: snapshot)
            try Task.checkCancellation()
            try bytes.write(to: url, options: .atomic)
        }
        writer = export
        Task {
            defer {
                working = false
                writer = nil
            }
            do {
                try await export.value
                studio.status = "Saved \(url.lastPathComponent)"
                studio.editor = nil
            } catch is CancellationError { studio.status = "Export canceled" } catch {
                studio.problem = error.localizedDescription
            }
        }
    }
}
