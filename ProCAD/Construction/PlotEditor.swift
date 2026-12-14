import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Publish the current view, any selected sequence or the full document
/// with exactly the same cut, visibility and annotation data as the canvas.
struct PlotEditor: View {
    enum Output: String, CaseIterable, Identifiable {
        case pdf = "Vector PDF"
        case image = "PNG image"
        case outlines = "DXF outlines"
        var id: String { rawValue }
        var ext: String { self == .pdf ? "pdf" : (self == .image ? "png" : "dxf") }
    }
    @ObservedObject var studio: Studio
    @State private var book: DrawingBook
    @State private var pages: [DrawingPage]
    @State private var current: String
    @State private var included: Set<String>
    @State private var output: Output = .pdf
    @State private var includeDraft = true
    @State private var width = 3800
    @State private var image: NSImage?
    @State private var sheet: Bluebook?
    @State private var issue: String?
    @State private var saving: Task<Void, Never>?
    @State private var completed = 0

    init(studio: Studio) {
        self.studio = studio
        let project = studio.project
        let book = project.sheets
        let levels = project.building?.levels ?? []
        let index = levels.firstIndex(where: { $0.id == studio.drawingLevel }) ?? 0
        let level = levels.isEmpty ? nil : levels[index]
        let fallback: DrawingKind =
            studio.mode == .landscape && project.defaultView != .grading ? .site : project.defaultView
        let page = book.page(studio.drawingKind ?? fallback, level: level, index: index)
        var options = book.set(for: project)
        if !options.contains(where: { $0.id == page.id }) { options.insert(page, at: 0) }
        for saved in book.pages
        where (!saved.items.isEmpty || !saved.annotations.isEmpty) && !options.contains(where: { $0.id == saved.id }) {
            options.append(saved)
        }
        _book = State(initialValue: book)
        _pages = State(initialValue: options)
        _current = State(initialValue: page.id)
        _included = State(initialValue: [page.id])
    }
    private var focus: DrawingPage { pages.first { $0.id == current } ?? pages[0] }
    private var exported: [DrawingPage] { output == .pdf ? pages.filter { included.contains($0.id) } : [focus] }
    private var key: String { current + "-" + book.style.rawValue + "-" + book.paper.rawValue + "-" + output.ext }
    var body: some View {
        VStack(spacing: 0) {
            EditorHeader(
                icon: "doc.on.doc", title: "Publish drawings",
                subtitle:
                    "Choose sheets and appearance for this export. Edit scales, layers and notes in the Drawings workspace."
            )
            HStack(spacing: 0) {
                sheetList.frame(width: 206)
                Separator(vertical: true)
                VStack(spacing: 9) {
                    HStack {
                        Picker("Style", selection: $book.style) {
                            ForEach(SheetStyle.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 305)
                        Spacer()
                        Picker("Paper", selection: $book.paper) {
                            ForEach(PaperSize.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().frame(width: 119)
                    }.disabled(output == .outlines)
                    ZStack {
                        Ink.canvas
                        if let image {
                            Image(nsImage: image).resizable().scaledToFit().padding(11)
                        } else if issue == nil {
                            ProgressView("Preparing preview…").controlSize(.small)
                        }
                        if let issue { Text(issue).foregroundStyle(Ink.amber).padding(15).floating().padding(12) }
                    }.clipShape(RoundedRectangle(cornerRadius: 7))
                    HStack {
                        Text(focus.number + "   ·   " + focus.kind.rawValue)
                        Spacer()
                        Text((sheet?.layout.label ?? "—") + "   /   " + book.paper.rawValue)
                    }.font(.system(size: 11, weight: .medium)).foregroundStyle(Ink.hint)
                }.padding(15).frame(width: 510)
                Separator(vertical: true)
                options.frame(width: 213)
            }.frame(height: 416).disabled(saving != nil)
            Separator()
            HStack(spacing: 10) {
                if let saving {
                    ProgressView(value: Double(completed), total: Double(max(1, exported.count))).frame(width: 130)
                    Text("Sheet \(min(completed+1,exported.count)) of \(exported.count)").monospacedDigit()
                    Spacer()
                    Button("Stop") { saving.cancel() }
                } else {
                    Button("Edit drawing") {
                        let target = focus
                        studio.afterDismiss = { model in
                            model.drawingKind = target.kind
                            if let level = target.levelID { model.drawingLevel = level }
                            model.mode = .drawings
                        }
                        studio.editor = nil
                    }
                    Spacer()
                    Button("Cancel") { studio.editor = nil }.keyboardShortcut(.cancelAction)
                    Button("Save " + output.ext.uppercased() + "…", action: save)
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(Ink.active)
                        .disabled(exported.isEmpty || sheet == nil || (issue != nil && exported.contains(focus)))
                }
            }.padding(16).controlSize(.large)
        }.frame(width: 931)
            .task(id: key) { await preview(focus) }
            .onDisappear { saving?.cancel() }
    }
    private var sheetList: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTag("Views")
                Spacer()
                if output == .pdf {
                    Button("All") { included = Set(pages.map(\.id)) }
                    Button("None") { included = [] }
                }
            }.controlSize(.small).padding(.horizontal, 10)
            ScrollView {
                VStack(spacing: 3) {
                    ForEach(pages) { p in
                        HStack(spacing: 7) {
                            if output == .pdf {
                                Toggle(
                                    "",
                                    isOn: Binding(
                                        get: { included.contains(p.id) },
                                        set: { v in
                                            if v { included.insert(p.id) } else { included.remove(p.id) }
                                        })
                                ).labelsHidden()
                            }
                            Button {
                                if included.count <= 1 && output == .pdf { included = [p.id] }
                                current = p.id
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(p.kind.rawValue).lineLimit(1)
                                    Text(p.number).font(.system(size: 10)).foregroundStyle(Ink.hint)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }.padding(.horizontal, 8).frame(height: 40)
                            .background(
                                current == p.id ? Ink.active.opacity(0.30) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6))
                    }
                }.padding(.horizontal, 8)
            }
        }.padding(.top, 14)
    }
    private var options: some View {
        VStack(alignment: .leading, spacing: 13) {
            SectionTag("Output")
            Picker("Format", selection: $output) {
                ForEach(Output.allCases) { Text($0.rawValue).tag($0) }
            }.labelsHidden()
            switch output {
            case .pdf:
                Readout(label: "Selected", value: "\(included.count) of \(pages.count)")
                Text("One vector page per checked view. Print at 100% to keep the stated scale.")
            case .image:
                Picker("Width", selection: $width) {
                    ForEach([2040, 3800, 5100, 6400], id: \.self) { n in Text("\(n) px").tag(n) }
                }
                Text("One sheet with the title block and annotations, in sRGB.")
            case .outlines:
                Toggle("Include 2D geometry", isOn: $includeDraft)
                Text(
                    "Model outlines and cuts at 1:1 in mm. Paper text, hatches, dimensions and plan references are omitted."
                )
                if includeDraft {
                    Text("Visible lines, boxes, circles, measured runs, areas and count points have separate layers.")
                }
            }
            Separator()
            if let model = sheet?.model {
                Readout(label: "Bodies", value: String(model.count))
                Readout(label: "Curved", value: String(model.curved))
                if model.curved > 0 { Text("Curved outlines use straight chords.") }
            }
            Spacer()
        }.font(.callout).foregroundStyle(Ink.hint).padding(14)
    }
    private func preview(_ page: DrawingPage) async {
        guard let scene = studio.scene else {
            issue = "Wait for the model to finish loading."
            return
        }
        let project = studio.project
        let book = book
        let token = CancelToken()
        issue = nil
        image = nil
        sheet = nil
        do {
            try await Task.sleep(for: .milliseconds(70))
            let work = Task.detached(priority: .userInitiated) {
                let model = try Linework(project: project, scene: scene, page: page, token: token)
                let value = Bluebook(project, model: model, page: page, book: book)
                return value
            }
            let result = try await withTaskCancellationHandler(
                operation: { try await work.value },
                onCancel: {
                    work.cancel()
                    token.cancel()
                })
            try Task.checkCancellation()
            sheet = result
            if output != .outlines { try result.validateExport() }
            guard
                let context = CGContext(
                    data: nil, width: 1260, height: Int(1260 * result.layout.page.height / result.layout.page.width),
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CADFailure("Cannot prepare a sheet preview.") }
            let s = 1260 / result.layout.page.width
            context.scaleBy(x: s, y: s)
            result.draw(context)
            if let cg = context.makeImage() { image = NSImage(cgImage: cg, size: .zero) }
        } catch is CancellationError { return } catch { issue = error.localizedDescription }
    }
    private func save() {
        guard let scene = studio.scene, let sheet, !exported.isEmpty, saving == nil else { return }
        let project = studio.project
        let book = book
        let output = output
        let includeDraft = includeDraft
        let width = width
        let pages = exported
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension: output.ext) { panel.allowedContentTypes = [type] }
        panel.nameFieldStringValue =
            studio.title + " – " + (pages.count > 1 ? "Drawing set" : pages[0].number) + "." + output.ext
        guard panel.runModal() == .OK, let url = panel.url else { return }
        completed = 0
        studio.problem = nil
        let token = CancelToken()
        let report: @Sendable (Int) -> Void = { n in Task { @MainActor in completed = n } }
        saving = Task { @MainActor in
            defer { saving = nil }
            let task = Task.detached(priority: .userInitiated) {
                let data: Data
                switch output {
                case .pdf:
                    data = try Bluebook.pdf(
                        project, scene: scene, book: book, pages: pages, token: token, progress: report)
                case .image: data = try sheet.png(longEdge: width)
                case .outlines: data = try sheet.outlines(includeDraft: includeDraft)
                }
                try Task.checkCancellation()
                try data.write(to: url, options: .atomic)
            }
            do {
                try await withTaskCancellationHandler(
                    operation: { try await task.value },
                    onCancel: {
                        task.cancel()
                        token.cancel()
                    })
                studio.status = "Saved " + url.lastPathComponent
                studio.editor = nil
            } catch is CancellationError { studio.status = "Sheet export canceled" } catch {
                studio.problem = error.localizedDescription
            }
        }
    }
}
