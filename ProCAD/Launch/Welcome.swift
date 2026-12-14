import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// A welcome window has no document, undo stack, or autosave file.
@MainActor final class Welcome: NSObject, NSWindowDelegate, ObservableObject {
    @Published var browsingExamples = false
    static let shared = Welcome()
    private(set) var window: NSWindow?
    private var intro: Studio?
    func showExamples() {
        if TemplateChooser.shared.window != nil { TemplateChooser.shared.cancel() }
        show()
        browsingExamples = true
    }
    func show(atLaunch: Bool = false) {
        browsingExamples = false
        if let chooser = TemplateChooser.shared.window {
            chooser.makeKeyAndOrderFront(nil)
            return
        }
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let player = Studio()
        if atLaunch { Opening.beginIfNeeded(in: player) }
        intro = player
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 496, height: 640),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window = w
        w.delegate = self
        w.isReleasedWhenClosed = false
        w.isRestorable = false
        w.title = "Welcome to ProCAD"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.isMovableByWindowBackground = true
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(srgbRed: 0.085, green: 0.097, blue: 0.12, alpha: 1)
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            w.standardWindowButton(button)?.isHidden = true
        }
        let view = NSHostingView(rootView: WelcomeRoot(player: player).preferredColorScheme(.dark))
        view.sizingOptions = []
        w.contentView = view
        resize(animate: false)
        w.makeKeyAndOrderFront(nil)
    }
    func resize(animate: Bool) {
        guard let w = window, let screen = w.screen ?? NSScreen.main else { return }
        let visible = screen.visibleFrame.insetBy(dx: 16, dy: 12)
        let playing = intro?.openingID != nil
        let width = min(visible.width, playing ? min(1120, visible.height * 1.6) : 496)
        let height = min(visible.height, playing ? width / 1.6 : 640)
        w.setFrame(
            NSRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height).integral,
            display: true, animate: animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    func dismiss() { window?.close() }
    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        window?.contentView = nil
        window = nil
        intro = nil
    }
    func importPlan() {
        guard let url = Studio.choosePlan() else { return }
        let empty = Project()
        do {
            let scene = try KernelScene.evaluate(empty)
            ProDocument.present(empty, scene: scene).studio?.loadPlan(url)
        } catch { NSApp.presentError(error) }
    }
    func open(_ url: URL) {
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { [weak self] doc, _, error in
            if let error { NSApp.presentError(error) }
            if doc != nil { self?.dismiss() }
        }
    }
}

private struct WelcomeRoot: View {
    @ObservedObject var player: Studio
    @ObservedObject var welcome = Welcome.shared
    var body: some View {
        ZStack {
            Group {
                if welcome.browsingExamples { ExampleLibrary() } else { WelcomePanel() }
            }.allowsHitTesting(player.openingID == nil).accessibilityHidden(player.openingID != nil)
                .opacity(player.openingID == nil ? 1 : 0)
            if let id = player.openingID {
                OpeningOverlay(studio: player, id: id).id(id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onChange(of: player.openingID) { _, value in
            if value == nil { DispatchQueue.main.async { Welcome.shared.resize(animate: true) } }
        }
        .onChange(of: player.problem) { _, problem in
            if let problem { NSApp.presentError(CADFailure(problem)) }
        }
    }
}

private enum Starter: String, CaseIterable {
    case house = "Juniper House & Garden"
    case studio = "Studio Takeoff"
    case kitchen = "Kitchen Showroom"
    case site = "Hillside Grading"
    case bearing = "Bearing Fixture"
    case courtyard = "Courtyard Building"
    case floorPlan = "Studio Floor Plan"
    var subtitle: String {
        switch self {
        case .house: "Architecture, landscape and walkthrough"
        case .studio: "2D blueprint and material estimates"
        case .kitchen: "Cabinets, counters and finishes"
        case .site: "Contours and earthwork"
        case .bearing: "Parametric part design"
        case .courtyard: "Wall openings, levels and terrace framing"
        case .floorPlan: "Import a DXF and review wall centerlines"
        }
    }
    var icon: String {
        switch self {
        case .house: "house"
        case .studio: "pencil.and.ruler"
        case .kitchen: "cabinet"
        case .site: "mountain.2"
        case .bearing: "gearshape.2"
        case .courtyard: "building.2"
        case .floorPlan: "map"
        }
    }
    @MainActor func open() {
        do {
            let project: Project
            switch self {
            case .house: project = try .juniper()
            case .studio: project = try .studioTakeoff()
            case .kitchen: project = try .showroom()
            case .site: project = try .hillside()
            case .bearing: project = .bearing
            case .courtyard: project = .courtyard
            case .floorPlan:
                let blank = Project()
                let scene = try KernelScene.evaluate(blank)
                ProDocument.present(blank, scene: scene).studio?.samplePlan()
                return
            }
            ProDocument.present(project)
        } catch { NSApp.presentError(error) }
    }
}

struct WelcomePanel: View {
    @State private var recent = [URL]()
    @State private var selection: Int?
    @State private var recoverable = false
    @FocusState private var focused: Bool
    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    }
    private var count: Int { recent.count }
    private func refresh() {
        recent = NSDocumentController.shared.recentDocumentURLs.filter { $0.pathExtension.lowercased() == "procad" }
        recoverable = (try? Recovery.shared.list().isEmpty) == false
        selection = recent.isEmpty ? nil : 0
        focused = true
    }
    private func open(_ index: Int) {
        if recent.indices.contains(index) {
            Welcome.shared.open(recent[index])
        }
    }
    var body: some View {
        GeometryReader { g in
            let compact = g.size.height < 600
            ZStack(alignment: .topLeading) {
                LinearGradient(
                    colors: [Color(red: 0.13, green: 0.15, blue: 0.185), Ink.panel], startPoint: .top, endPoint: .bottom
                )
                VStack(spacing: 0) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit()
                        .frame(width: compact ? 92 : 126, height: compact ? 92 : 126)
                    Text("ProCAD").font(.system(size: 21, weight: .bold)).tracking(-0.45)
                    Text("Version " + version).font(.system(size: 13)).foregroundStyle(Ink.hint).padding(.top, 3)
                    actions.padding(.top, compact ? 16 : 21)
                    projects.padding(.top, 16)
                    HStack {
                        if recoverable {
                            Button("Recover a model…") { ProDocument.present(Project()).studio?.editor = .recovery }
                                .foregroundStyle(Ink.amber)
                        }
                        Spacer()
                        if !recent.isEmpty {
                            Button("Clear Recents") {
                                NSDocumentController.shared.clearRecentDocuments(nil)
                                refresh()
                            }
                        }
                    }.buttonStyle(.plain).foregroundStyle(Ink.hint).font(.system(size: 11)).frame(height: 30)
                }.frame(width: min(g.size.width - 52, 444))
                    .padding(.top, compact ? 36 : 54).padding(.bottom, 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Button(action: Welcome.shared.dismiss) {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .regular))
                        .frame(width: 36, height: 36).background(Color.white.opacity(0.045), in: Circle())
                        .overlay(Circle().strokeBorder(Ink.stroke))
                }.buttonStyle(.plain).help("Close welcome window").accessibilityLabel("Close welcome window").padding(
                    19)
            }
        }
        .foregroundStyle(Ink.text).onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if note.object as? NSWindow === Welcome.shared.window { refresh() }
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button("Open…") { NSDocumentController.shared.openDocument(nil) }.buttonStyle(WelcomeAction())
            Button("Import Plan…", action: Welcome.shared.importPlan).buttonStyle(WelcomeAction()).frame(width: 110)
            Button("New Project…", action: TemplateChooser.shared.show)
                .buttonStyle(WelcomeAction())
                .frame(width: 114)
                .accessibilityHint("Choose a template for a new project")
            Button("Examples", action: Welcome.shared.showExamples).buttonStyle(WelcomeAction())
                .accessibilityHint("Browse example projects")
        }.font(.system(size: 13, weight: .medium))
    }

    private var projects: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    heading("Recent projects")
                    if !recent.isEmpty {
                        ForEach(Array(recent.enumerated()), id: \.offset) { i, url in
                            row(
                                i, url.deletingPathExtension().lastPathComponent,
                                (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath,
                                "doc.richtext"
                            ).id(i)
                        }
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "clock.arrow.circlepath").font(.system(size: 25, weight: .light))
                                .foregroundStyle(Ink.hint).padding(.bottom, 4)
                            Text("No recent projects").font(.system(size: 14, weight: .semibold))
                            Text("Projects you open or save will appear here.").font(.system(size: 12)).foregroundStyle(
                                Ink.hint)
                        }.frame(maxWidth: .infinity).padding(.top, 54)
                    }
                }.padding(8)
            }
            .background(Color.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Ink.stroke))
            .focusable().focusEffectDisabled().focused($focused)
            .onKeyPress(.return) {
                if let selection { open(selection) }
                return .handled
            }
            .onKeyPress(.downArrow) {
                if count > 0 { selection = min(count - 1, (selection ?? -1) + 1) }
                return .handled
            }
            .onKeyPress(.upArrow) {
                if count > 0 { selection = max(0, (selection ?? 1) - 1) }
                return .handled
            }
            .onChange(of: selection) { _, value in if let value { proxy.scrollTo(value) } }
        }
    }
    private func heading(_ title: String) -> some View {
        SectionTag(title).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 11).padding(.vertical, 7)
    }
    private func row(_ i: Int, _ title: String, _ subtitle: String, _ icon: String) -> some View {
        let selected = i == selection
        return HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 19, weight: .medium)).frame(width: 25, height: 27)
                .foregroundStyle(selected ? Color.white : Ink.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(subtitle).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(selected ? Color.white.opacity(0.76) : Ink.hint)
            }
            Spacer(minLength: 1)
            if selected {
                Button {
                    open(i)
                } label: {
                    Image(systemName: "return").frame(width: 22, height: 28).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Open " + title).accessibilityLabel("Open " + title)
            }
        }.padding(.horizontal, 11).frame(height: 46)
            .background(
                selected ? Color(red: 0.076, green: 0.339, blue: 0.365) : .clear, in: RoundedRectangle(cornerRadius: 9)
            )
            .contentShape(Rectangle()).onTapGesture(count: 2) { open(i) }
            .onTapGesture {
                focused = true
                selection = i
            }
            .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
            .accessibilityAction { open(i) }
    }
}

private struct WelcomeAction: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label.frame(maxWidth: .infinity, minHeight: 36, maxHeight: 36)
            .background(Color.white.opacity(pressed ? 0.24 : hovered ? 0.17 : 0.105), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.white.opacity(hovered || pressed ? 0.13 : 0.025)))
            .contentShape(Capsule())
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.10), value: hovered)
    }
}

private struct ExampleLibrary: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    Welcome.shared.browsingExamples = false
                } label: {
                    Label("Back", systemImage: "chevron.left").font(.system(size: 13, weight: .medium))
                }.buttonStyle(WelcomeAction()).frame(width: 85).keyboardShortcut(.cancelAction)
                Spacer()
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 42, height: 42)
            }.padding(.top, 23).padding(.bottom, 14)
            Text("Examples").font(.system(size: 24, weight: .bold)).tracking(-0.4)
            Text("Choose a project to open an editable copy.").font(.system(size: 13)).foregroundStyle(Ink.hint)
                .padding(.top, 4).padding(.bottom, 19)
            ScrollView {
                VStack(spacing: 7) {
                    ForEach(Starter.allCases, id: \.self) { item in
                        Button {
                            item.open()
                        } label: {
                            HStack(spacing: 13) {
                                Image(systemName: item.icon).font(.system(size: 18, weight: .medium)).foregroundStyle(
                                    Ink.blue
                                )
                                .frame(width: 39, height: 39).background(
                                    Ink.active.opacity(0.19), in: RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.rawValue).font(.system(size: 14, weight: .semibold))
                                    Text(item.subtitle).font(.system(size: 12)).foregroundStyle(Ink.hint)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Ink.hint).font(
                                    .system(size: 12, weight: .medium))
                            }.padding(.horizontal, 13).frame(height: 57).contentShape(Rectangle())
                        }.buttonStyle(ExampleRowStyle())
                    }
                }
            }
        }.padding(.horizontal, 26).padding(.bottom, 20).foregroundStyle(Ink.text)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.13, green: 0.15, blue: 0.185), Ink.panel], startPoint: .top, endPoint: .bottom
                ))
    }
}

private struct ExampleRowStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(
            Color.white.opacity(configuration.isPressed ? 0.16 : hovered ? 0.10 : 0.05),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Ink.stroke))
        .onHover { hovered = $0 }
    }
}
