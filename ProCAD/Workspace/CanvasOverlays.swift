import Combine
import SwiftUI
import simd

struct CanvasOverlays: View {
    @ObservedObject var studio: Studio
    @State private var motion: Camera?
    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                HStack(alignment: .top) {
                    HStack(spacing: 2) {
                        ForEach(PickFilter.allCases) { filter in
                            ToolButton(
                                active: studio.filter == filter, tip: "Select " + filter.title.lowercased(),
                                action: {
                                    if studio.measuring { studio.setMeasure(false) }
                                    studio.filter = filter
                                }
                            ) {
                                HStack(spacing: 5) {
                                    Image(systemName: filter.icon).font(.system(size: filter == .vertex ? 7 : 11))
                                    Text(filter.title).font(.system(size: 11, weight: .medium))
                                }.padding(.horizontal, 8).frame(height: 25)
                            }
                        }
                    }.padding(4).floating()
                    Spacer()
                    VStack(spacing: 4) {
                        OrientationCube(camera: motion ?? studio.settings.camera) { studio.angle($0) }
                        Menu {
                            ForEach(Angle.allCases) { angle in Button(angle.rawValue) { studio.angle(angle) } }
                        } label: {
                            Label("Views", systemImage: "chevron.down").font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 9).padding(.vertical, 4).floating()
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    }
                }
                Spacer()
                if !studio.isolation.isEmpty {
                    Button("Exit isolation") { studio.isolate([]) }.padding(8).floating().padding(.bottom, 8)
                }
                if studio.measuring {
                    HStack(spacing: 9) {
                        Image(systemName: "ruler").foregroundStyle(Ink.blue)
                        if studio.measurePoints.count == 2 {
                            let distance = simd_distance(studio.measurePoints[0], studio.measurePoints[1])
                            Text(studio.project.units == .imperial
                                ? DrawingUnits.imperial.length(distance) : distance.display(6) + " mm")
                                .font(.system(size: 14, weight: .semibold)).monospacedDigit().textSelection(.enabled)
                            Button("Reset") { studio.measurePoints = [] }
                        } else {
                            Text(studio.measurePoints.isEmpty ? "Pick a vertex" : "Pick a second vertex")
                        }
                        Glyph(icon: "xmark", tip: "Finish measurement") { studio.setMeasure(false) }
                    }.padding(.horizontal, 12).padding(.vertical, 6).floating().padding(.bottom, 12)
                }
                if let z = studio.settings.section {
                    let b = studio.bounds
                    HStack(spacing: 10) {
                        Text("Section Z")
                        Slider(
                            value: Binding(
                                get: { studio.settings.section ?? z }, set: { studio.settings.section = $0 }),
                            in: b.lo.z...max(b.hi.z, b.lo.z + 1e-5)
                        )
                        .frame(width: 150)
                        Text(studio.project.units.length(z)).monospacedDigit()
                        Glyph(icon: "xmark", tip: "Close section") { studio.settings.section = nil }
                    }.padding(.horizontal, 12).padding(.vertical, 6).floating().padding(.bottom, 12)
                }
                HStack {
                    HStack(spacing: 3) {
                        Glyph(icon: "arrow.up.left.and.arrow.down.right", tip: "Fit model  F") { studio.fit() }
                        Glyph(icon: "cube", tip: "Isometric  ⌘1") { studio.angle(.iso) }
                        Glyph(
                            icon: "view.3d", tip: "Perspective projection", active: studio.settings.camera.perspective
                        ) { studio.settings.camera.perspective.toggle() }
                        Separator(vertical: true).frame(height: 16).padding(.horizontal, 4)
                        Glyph(icon: "grid", tip: "Grid  G", active: studio.settings.grid) {
                            studio.settings.grid.toggle()
                        }
                        Glyph(
                            icon: "square.stack.3d.up", tip: "Horizontal section",
                            active: studio.settings.section != nil
                        ) {
                            studio.settings.section = studio.settings.section == nil ? studio.bounds.center.z : nil
                        }
                        Glyph(icon: "cube.transparent", tip: "Wireframe", active: studio.settings.style == .wire) {
                            studio.settings.style = studio.settings.style == .wire ? .studio : .wire
                        }
                    }.padding(5).floating()
                }
            }.padding(16)
            if studio.scene != nil && studio.project.features.isEmpty {
                VStack(spacing: 14) {
                    Text(emptyTitle).font(.system(size: 21, weight: .semibold))
                    HStack(spacing: 10) {
                        switch studio.mode {
                        case .interiors:
                            Button("Draw walls") { studio.togglePlan() }
                            Button("Place furniture") { studio.editor = .site(.fixture) }
                            Button("Add cabinets") { studio.editor = .cabinetry }
                        case .exterior:
                            Button("Draw walls") { studio.togglePlan() }
                            Button("Add deck") { studio.construction(.deck) }
                            Button("Import plan…") { studio.importPlan() }
                        case .landscape:
                            Button("Site grade") { studio.editor = .grade(nil) }
                            Button("Plant a tree") { studio.construction(.tree) }
                            Button("Lay paving") { studio.construction(.paving) }
                        default:
                            Button("Draw sketch") {
                                studio.editor = .sketch(Feature(name: "Sketch extrusion", operation: .extrude))
                            }
                            Button("Add block") { studio.create(.block) }
                            Button("Import plan…") { studio.importPlan() }
                        }
                    }
                }.padding(24).floating()
            }
            if studio.measuring {
                Canvas { ctx, size in
                    var previous: CGPoint?
                    for v in studio.measurePoints {
                        guard let pt = (motion ?? studio.settings.camera).project(v, size: size) else { continue }
                        if let previous {
                            var line = Path()
                            line.move(to: previous)
                            line.addLine(to: pt)
                            ctx.stroke(line, with: .color(Ink.amber), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
                        }
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: pt.x - 4, y: pt.y - 4, width: 8, height: 8)),
                            with: .color(Ink.amber))
                        previous = pt
                    }
                }.allowsHitTesting(false)
            }
        }.onReceive(studio.motion.$pose) { motion = $0 }
    }
    private var emptyTitle: String {
        switch studio.mode {
        case .interiors: "Plan an interior"
        case .exterior: "Design an exterior"
        case .landscape: "Lay out a site"
        default: "Start a model"
        }
    }
}

private struct OrientationCube: View {
    var camera: Camera
    var set: (Angle) -> Void
    private struct Side {
        var path: Path
        var center: CGPoint
        var angle: Angle
        var light: Double
    }
    private var faces: [Side] {
        var result: [Side] = []
        let directions: [Point3] = [Point3(1, 0, 0), Point3(0, 1, 0), Point3(0, 0, 1)]
        func point(_ p: Point3) -> CGPoint {
            CGPoint(x: 48 + simd_dot(p, camera.right) * 25, y: 45 - simd_dot(p, camera.up) * 25)
        }
        for i in 0..<3 {
            let front = camera.outward[i] > 0
            let n = directions[i] * (front ? 1.0 : -1.0)
            let u = directions[(i + 1) % 3]
            let v = directions[(i + 2) % 3]
            let light = abs(camera.outward[i])
            guard light > 0.01 else { continue }
            var p = Path()
            let verts = [n - u - v, n + u - v, n + u + v, n - u + v]
            p.addLines(verts.map(point))
            p.closeSubpath()
            let angle: Angle =
                i == 0 ? (front ? .right : .left) : i == 1 ? (front ? .back : .front) : (front ? .top : .bottom)
            result.append(Side(path: p, center: point(n), angle: angle, light: light))
        }
        return result
    }
    var body: some View {
        Canvas { context, _ in
            for side in faces {
                let top = side.angle == .top
                context.fill(
                    side.path, with: .color(top ? Color(red: 0.25, green: 0.37, blue: 0.52) : Ink.bar.opacity(0.94)))
                context.stroke(side.path, with: .color(Ink.hint.opacity(0.86)), lineWidth: 1)
                if side.light > 0.4 {
                    context.draw(
                        Text(side.angle.rawValue.uppercased()).font(.system(size: 8, weight: .bold)).foregroundColor(
                            Ink.text), at: side.center)
                }
            }
        }
        .frame(width: 96, height: 88)
        .contentShape(Rectangle())
        .onTapGesture { pt in set(faces.first { $0.path.contains(pt) }?.angle ?? .iso) }
        .help("Click a cube face to align the view")
    }
}
