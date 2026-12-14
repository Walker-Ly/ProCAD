import SwiftUI

struct PlanSplit<Board: View>: View {
    @ObservedObject var draft: DraftingSession
    @ObservedObject var studio: Studio
    @ViewBuilder let board: () -> Board
    @State private var fraction = 0.53
    @State private var starting: Double?
    var body: some View {
        GeometryReader { g in
            let width = max(1, g.size.width - 9)
            let minimum = min(285, width * 0.48)
            let split = min(width - minimum, max(minimum, width * fraction))
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    HStack(spacing: 7) {
                        SectionTag("2D")
                        Picker("Drawing", selection: Binding(get: { draft.kind }, set: draft.view)) {
                            ForEach(DrawingKind.allCases) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().frame(maxWidth: 149)
                        Spacer(minLength: 0)
                        if let level = draft.level, let levels = studio.project.building?.levels {
                            Picker("Level", selection: Binding(get: { level.id }, set: draft.switchLevel)) {
                                ForEach(levels) { Text($0.name).tag($0.id) }
                            }.labelsHidden().frame(maxWidth: 112)
                        }
                        Glyph(
                            icon: "arrow.up.left.and.arrow.down.right", tip: "Fit plan  F", size: 22, action: draft.fit)
                    }.padding(.horizontal, 9).controlSize(.small).frame(height: 37).background(Ink.panel)
                    board()
                }.frame(width: split)
                Rectangle().fill(Ink.bar)
                    .overlay(Capsule().fill(Ink.hint.opacity(0.65)).frame(width: 3, height: 34))
                    .contentShape(Rectangle())
                    .onHover { hovering in if hovering { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { gesture in
                                if starting == nil { starting = split }
                                fraction = min(
                                    1 - minimum / width,
                                    max(minimum / width, ((starting ?? split) + gesture.translation.width) / width))
                            }.onEnded { _ in starting = nil }
                    )
                    .onTapGesture(count: 2) { fraction = 0.53 }
                    .frame(width: 9).help("Drag to resize · Double-click to reset")
                PlanModel(studio: studio, draft: draft, preview: draft.preview).frame(width: width - split)
            }
        }
    }
}

private struct PlanModel: View {
    @ObservedObject var studio: Studio
    @ObservedObject var draft: DraftingSession
    @ObservedObject var preview: PlanPreview
    @State private var cutaway = false
    @State private var cutHeight = 1050.0
    private var levelZ: Double { draft.level?.elevation ?? 0 }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Circle().fill(preview.display != nil ? Ink.blue : Ink.green).frame(width: 6, height: 6)
                SectionTag(preview.display == nil ? "3D" : "Preview")
                Spacer(minLength: 0)
                Picker("Render style", selection: $studio.settings.style) {
                    ForEach(RenderStyle.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(maxWidth: 106)
                Glyph(icon: "scissors", tip: "Cut away the top to see inside", active: cutaway, size: 23) {
                    cutaway.toggle()
                    studio.settings.section = cutaway ? levelZ + cutHeight : nil
                }
                Glyph(icon: "cube", tip: "Reset isometric view", size: 23) {
                    studio.settings.camera.look(.iso)
                    studio.settings.camera.elevation = 0.88
                    studio.fitPlan()
                }
                Glyph(icon: "scope", tip: "Automatically fit the model after edits", active: studio.trackPlan, size: 23)
                {
                    studio.trackPlan.toggle()
                    if studio.trackPlan { studio.fitPlan() }
                }
                Menu {
                    Button("Fit model") { studio.fitPlan() }
                    Toggle("Perspective", isOn: $studio.settings.camera.perspective)
                    Toggle("Ground grid", isOn: $studio.settings.grid)
                    Toggle("Shadows", isOn: $studio.settings.shadows)
                    Picker("Background", selection: $studio.settings.backdrop) {
                        ForEach(Backdrop.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Lighting", selection: $studio.settings.mood) {
                        ForEach(LightMood.allCases) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }.menuStyle(.borderlessButton).fixedSize()
            }.padding(.horizontal, 9).controlSize(.small).frame(height: 37).background(Ink.panel)
            if cutaway {
                HStack {
                    Text("Cut")
                    Slider(value: $cutHeight, in: 100...5000, step: 25)
                    Text(studio.project.units.length(cutHeight)).monospacedDigit()
                }.padding(.horizontal, 12).frame(height: 34).background(Ink.bar)
            }
            ZStack {
                Ink.canvas
                if let device = studio.device {
                    Viewport(studio: studio, device: device, preview: preview)
                } else {
                    ProgressView("Preparing 3D…")
                }
                VStack {
                    Spacer()
                    if let warning = preview.warning {
                        Text(warning).foregroundStyle(Ink.amber).fixedSize(horizontal: false, vertical: true)
                            .padding(9).floating()
                    } else if studio.project.visibleCount == 0 && preview.display == nil {
                        Label("Draw a wall or room to begin", systemImage: "pencil.and.ruler").padding(11).floating()
                    } else {
                        Text("Drag to orbit   ·   Shift-drag to pan   ·   Scroll to zoom")
                            .font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.75).padding(8).floating()
                    }
                }.padding(12).allowsHitTesting(false)
            }.clipped()
        }.onChange(of: studio.appearanceRevision) { _, _ in
            if studio.trackPlan { studio.fitPlan() }
            if cutaway { studio.settings.section = levelZ + cutHeight }
        }
        .onChange(of: cutHeight) { _, _ in if cutaway { studio.settings.section = levelZ + cutHeight } }
        .onChange(of: levelZ) { _, _ in if cutaway { studio.settings.section = levelZ + cutHeight } }
        .onDisappear { if cutaway { studio.settings.section = nil } }
    }
}
