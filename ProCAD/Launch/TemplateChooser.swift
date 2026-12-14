import AppKit
import Combine
import SwiftUI

/// One transient chooser, independent of open documents and their undo stacks.
@MainActor final class TemplateChooser: NSObject, NSWindowDelegate, ObservableObject {
    static let shared = TemplateChooser()
    private(set) var window: NSWindow?
    private var returnToWelcome = false
    @Published var selection: ProjectTemplate = .blueprint
    @Published var name = ""
    @Published var units = DrawingUnits.projectDefault
    @Published var includeStarter = true
    @Published var filter = "" {
        didSet {
            if !matches.contains(selection), let first = matches.first { selection = first }
        }
    }
    @Published private(set) var issue: String?
    var matches: [ProjectTemplate] {
        let words = filter.split(whereSeparator: \.isWhitespace)
        return ProjectTemplate.allCases.filter { choice in
            let terms = choice.title + " " + choice.detail
            return words.allSatisfy { terms.localizedCaseInsensitiveContains(String($0)) }
        }
    }
    var valid: Bool { matches.contains(selection) && name.count <= 256 && !name.contains(where: \.isNewline) }
    func move(_ delta: Int) {
        let list = matches
        guard let i = list.firstIndex(of: selection) else { return }
        selection = list[min(max(0, i + delta), list.count - 1)]
    }
    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        filter = ""
        name = ""
        units = .projectDefault
        includeStarter = true
        selection = .blueprint
        issue = nil
        returnToWelcome = Welcome.shared.window?.isVisible == true
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 850, height: 476),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window = w
        w.isRestorable = false
        w.isReleasedWhenClosed = false
        w.title = "New Project"
        w.titleVisibility = .hidden
        w.titlebarAppearsTransparent = true
        w.backgroundColor = NSColor(srgbRed: 0.106, green: 0.119, blue: 0.145, alpha: 1)
        w.appearance = NSAppearance(named: .darkAqua)
        w.delegate = self
        let content = NSHostingView(rootView: TemplatePicker(chooser: self).preferredColorScheme(.dark))
        content.sizingOptions = []
        w.contentView = content
        w.center()
        if returnToWelcome { Welcome.shared.window?.orderOut(nil) }
        w.makeKeyAndOrderFront(nil)
    }
    func cancel() { window?.close() }
    func dismissForDocument() {
        returnToWelcome = false
        window?.close()
    }
    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        window?.contentView = nil
        window = nil
        if returnToWelcome { Welcome.shared.window?.makeKeyAndOrderFront(nil) }
        returnToWelcome = false
    }
    @discardableResult func create() -> ProDocument? {
        guard window != nil, valid else { return nil }
        do {
            let project = try selection.makeProject(name: name, units: units, includeStarter: includeStarter)
            return ProDocument.present(project)
        } catch {
            issue = error.localizedDescription
            return nil
        }
    }
}

private struct TemplatePicker: View {
    @ObservedObject var chooser: TemplateChooser
    @FocusState private var gridFocused: Bool
    private var current: ProjectTemplate { chooser.selection }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Choose a template for your new project").font(.system(size: 19, weight: .semibold)).tracking(
                    -0.35)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Ink.hint)
                    TextField("Filter", text: $chooser.filter).textFieldStyle(.plain)
                        .onSubmit { chooser.create() }
                    if !chooser.filter.isEmpty {
                        Button {
                            chooser.filter = ""
                            gridFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Ink.hint)
                        }.buttonStyle(.plain).accessibilityLabel("Clear filter")
                    }
                }.padding(.horizontal, 9).frame(width: 180, height: 28).insetWell()
            }.padding(.horizontal, 28).padding(.top, 32).padding(.bottom, 17)
            Separator()
            HStack(spacing: 10) {
                if chooser.matches.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.title)
                        Text("No matching templates").font(.headline)
                        Button("Show all templates") {
                            chooser.filter = ""
                            gridFocused = true
                        }
                    }.frame(maxWidth: .infinity)
                } else {
                    ForEach(chooser.matches) { option in
                        TemplateTile(choice: option, selected: option == current) {
                            gridFocused = true
                            chooser.selection = option
                        } open: {
                            chooser.selection = option
                            chooser.create()
                        }
                    }
                    if chooser.matches.count < ProjectTemplate.allCases.count { Spacer(minLength: 0) }
                }
            }.frame(maxWidth: .infinity).padding(.horizontal, 25).frame(height: 181)
                .background(Color.black.opacity(0.18))
                .focusable().focusEffectDisabled().focused($gridFocused)
                .onKeyPress(.leftArrow) {
                    chooser.move(-1)
                    return .handled
                }
                .onKeyPress(.rightArrow) {
                    chooser.move(1)
                    return .handled
                }
                .onKeyPress(.return) {
                    chooser.create()
                    return .handled
                }
            Separator()
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(current.title).font(.system(size: 16, weight: .semibold))
                    Text(current.detail).foregroundStyle(Ink.hint).font(.system(size: 13)).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(width: 300, alignment: .leading)
                Separator(vertical: true)
                VStack(alignment: .leading, spacing: 11) {
                    HStack {
                        Text("Project name").frame(width: 90, alignment: .trailing)
                        TextField(current.defaultName, text: $chooser.name)
                            .textFieldStyle(.roundedBorder).onSubmit { chooser.create() }
                    }
                    HStack {
                        Text("Units").frame(width: 90, alignment: .trailing)
                        if current == .mechanical {
                            Text("Millimeters").foregroundStyle(Ink.hint).padding(.leading, 5)
                        } else {
                            Picker("Units", selection: $chooser.units) {
                                ForEach(DrawingUnits.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.labelsHidden().pickerStyle(.segmented)
                        }
                    }
                    if let starter = current.starterDescription {
                        Toggle(starter, isOn: $chooser.includeStarter).font(.system(size: 12))
                    } else {
                        Label("Opens in live 2D + 3D", systemImage: "rectangle.split.2x1")
                            .font(.system(size: 12)).foregroundStyle(Ink.blue).padding(.leading, 98)
                    }
                }.frame(maxWidth: .infinity)
            }.padding(.horizontal, 30).padding(.vertical, 20).frame(maxHeight: .infinity, alignment: .top)
                .opacity(chooser.matches.isEmpty ? 0 : 1).disabled(chooser.matches.isEmpty)
            Separator()
            HStack(spacing: 11) {
                if let message = chooser.issue {
                    Text(message).foregroundStyle(Ink.amber)
                } else if chooser.name.count > 256 {
                    Text("Use up to 256 characters for the project name.").foregroundStyle(Ink.amber)
                }
                Spacer()
                Button("Cancel", action: chooser.cancel).keyboardShortcut(.cancelAction)
                Button {
                    chooser.create()
                } label: {
                    Text("Create").frame(minWidth: 65)
                }
                .buttonStyle(.borderedProminent).tint(Ink.active).keyboardShortcut(.defaultAction)
                .disabled(!chooser.valid)
            }.padding(.horizontal, 24).frame(height: 64).controlSize(.large).background(Color.black.opacity(0.11))
        }.font(.system(size: 13)).foregroundStyle(Ink.text).tint(Ink.blue)
            .background(Color(red: 0.106, green: 0.119, blue: 0.145))
            .ignoresSafeArea().onAppear { gridFocused = true }
    }
}

private struct TemplateTile: View {
    let choice: ProjectTemplate
    let selected: Bool
    let select: () -> Void
    let open: () -> Void
    @State private var hovered = false
    var body: some View {
        VStack(spacing: 6) {
            TemplateIllustration(template: choice).frame(width: 114, height: 100).accessibilityHidden(true)
            Text(choice.title).font(.system(size: 12, weight: selected ? .semibold : .medium))
                .lineLimit(1).foregroundStyle(selected ? Color.white : Ink.text)
        }.frame(width: 152, height: 142)
            .background(
                selected ? Ink.active.opacity(0.32) : Color.white.opacity(hovered ? 0.08 : 0.025),
                in: RoundedRectangle(cornerRadius: 13)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13).strokeBorder(
                    selected ? Ink.blue : Ink.stroke, lineWidth: selected ? 2 : 1)
            )
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
            .onTapGesture(perform: select)
            .simultaneousGesture(TapGesture(count: 2).onEnded { open() })
            .accessibilityElement(children: .ignore).accessibilityLabel(choice.title)
            .accessibilityAddTraits(selected ? [.isSelected, .isButton] : .isButton)
            .accessibilityAction { select() }
            .accessibilityAction(named: "Create project", open)
    }
}
