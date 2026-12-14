import SwiftUI

struct ContentView: View {
    @ObservedObject var studio: Studio
    @State private var deviceProblem: String?
    @State private var attempt = 0
    var body: some View {
        ZStack {
            Group {
                if let session = studio.walk { WalkthroughView(session: session) } else { workspace }
            }
            .allowsHitTesting(studio.openingID == nil)
            .accessibilityHidden(studio.openingID != nil)
            if let id = studio.openingID {
                OpeningOverlay(studio: studio, id: id).id(id).transition(.opacity).zIndex(10)
            }
        }
        .ignoresSafeArea(.container, edges: .top)
    }
    private var workspace: some View {
        VStack(spacing: 0) {
            TitleStrip(studio: studio)
            Separator()
            if studio.mode == .drawings {
                DrawingSpace(studio: studio)
            } else {
                modelSpace
            }
        }
        .font(.system(size: 12)).foregroundStyle(Ink.text)
        .background(Ink.panel).tint(Ink.blue)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(
            item: $studio.editor,
            onDismiss: {
                studio.problem = nil
                let action = studio.afterDismiss
                studio.afterDismiss = nil
                action?(studio)
            }
        ) { editor in
            EditorSheet(studio: studio, editor: editor)
        }
        .task(id: attempt) {
            guard studio.device == nil else { return }
            do {
                deviceProblem = nil
                studio.device = try await Task.detached(priority: .userInitiated) { try VisionDevice() }.value
            } catch { deviceProblem = error.localizedDescription }
        }
    }
    @ViewBuilder private var modelSpace: some View {
        switch studio.mode {
        case .design: ToolShelf(studio: studio)
        case .build: ConstructionShelf(studio: studio)
        case .interiors: InteriorsShelf(studio: studio)
        case .exterior, .landscape: GroundsShelf(studio: studio)
        case .drawings: EmptyView()
        }
        Separator()
        HStack(spacing: 0) {
            if studio.showBrowser {
                BrowserPanel(studio: studio).frame(width: 221)
                Separator(vertical: true)
            }
            ZStack {
                Ink.canvas
                if let device = studio.device {
                    Viewport(studio: studio, device: device)
                    ModelingRefinement(studio: studio, motion: studio.motion, device: device)
                    CanvasOverlays(studio: studio)
                } else if let error = deviceProblem {
                    VStack {
                        Text(error)
                        Button("Retry ProVision") { attempt += 1 }
                    }
                } else {
                    ProgressView("Preparing ProVision…")
                }
                if studio.editor == nil && studio.problem != nil {
                    VStack {
                        Spacer()
                        MessageBar(studio: studio).padding(.bottom, 72)
                    }.padding(.horizontal, 22)
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            if studio.showInspector {
                Separator(vertical: true)
                Inspector(studio: studio).frame(width: 259)
            }
        }
        Separator()
        StatusStrip(studio: studio)
    }
}
