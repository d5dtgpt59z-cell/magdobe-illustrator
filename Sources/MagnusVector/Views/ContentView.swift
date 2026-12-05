import AppKit
import SwiftUI

struct ContentView: View {
    @ObservedObject var document: VectorDocument
    @StateObject private var session: EditorSession
    @State private var dismissedQuickStart = false
    init(document: VectorDocument) {
        self.document = document
        _session = StateObject(wrappedValue: EditorSession(document: document))
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Label(session.tool.title, systemImage: session.tool.symbol).fontWeight(.medium)
                Divider().frame(height: 16)
                Text(session.tool.hint).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).frame(height: 38)
            Divider()
            if let groupID = session.isolatedGroupID {
                HStack(spacing: 8) {
                    Button { session.exitGroup() } label: { Label("Back", systemImage: "chevron.left") }
                        .buttonStyle(.borderless).help("Exit this group (Escape)")
                    Image(systemName: "folder")
                    Text("Editing \(document.hierarchyIndex.nodes[groupID]?.name ?? "Group")").fontWeight(.medium)
                    Text("Double-click a nested group to go deeper").foregroundStyle(.secondary)
                    Spacer()
                }.font(.system(size: 11)).padding(.horizontal, 16).frame(height: 30)
                Divider()
            }
            HStack(spacing: 0) {
                ToolRail(session: session)
                Divider()
                VectorCanvas(session: session, document: document)
                    .accessibilityLabel("Vector artboard")
                Divider()
                VStack(spacing: 0) {
                    if document.project.shapes.isEmpty, document.project.nadeau == nil, !dismissedQuickStart {
                        EmptyCanvasActions(
                            draw: {
                                session.selectTool(.pencil)
                                dismissedQuickStart = true
                            },
                            openProject: { NSDocumentController.shared.openDocument(nil) },
                            generate: { session.showGeneration = true },
                            makeBox: { session.showNadeau = true },
                            showTour: { session.showQuickTour = true },
                            dismiss: { dismissedQuickStart = true }
                        )
                        Divider()
                    }
                    InspectorView(session: session, document: document)
                }.frame(width: 272)
            }
            Divider()
            HStack(spacing: 12) {
                Image(systemName: "point.3.connected.trianglepath.dotted").foregroundStyle(.tint)
                Text("MAGDOBE ILLUSTRATOR").font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1)
                Text("\(document.project.shapes.count) objects").foregroundStyle(.secondary)
                Spacer()
                if !session.selection.isEmpty { Text("\(session.selection.count) selected").foregroundStyle(.secondary) }
                Button { session.zoom = max(0.02, session.zoom / 1.25) } label: { Image(systemName: "minus") }.buttonStyle(.borderless).help("Zoom out")
                Text("\(Int(session.zoom * 100))% ").monospacedDigit().frame(width: 48)
                Button { session.zoom = min(32, session.zoom * 1.25) } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help("Zoom in")
                Button("Fit") { session.fit() }.buttonStyle(.borderless).help("Fit the whole artboard in the window (⌘0)")
            }.font(.system(size: 11)).padding(.horizontal, 16).frame(height: 30)
        }
        .frame(minWidth: 1050, minHeight: 680)
        .focusedSceneObject(session)
        .background(PaperTexture.surface)
        .preferredColorScheme(.light)
        .tint(PaperTexture.accent)
        .sheet(isPresented: $session.showQuickTour) {
            QuickTourView(title: "Magdobe Quick Tour", steps: Self.tourSteps, finishTitle: "Try the Pencil",
                          onClose: { session.showQuickTour = false }, onFinish: {
                session.selectTool(.pencil)
                dismissedQuickStart = true
                session.showQuickTour = false
            }).frame(width: 470).padding(14).background(PaperTexture.surface)
        }
        .sheet(isPresented: $session.showNadeau) { NadeauView(session: session) }
        .sheet(isPresented: $session.showGeneration) { GenerationView(session: session) }
        .sheet(isPresented: $session.showProductionSetup) { ProductionSetupView(session: session, project: document.project) }
        .sheet(item: $session.exportFormat) { format in
            ArtworkSaveView(project: document.project, initialFormat: format, includesProject: false)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Label("Magdobe Illustrator", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
            }
            ToolbarItemGroup {
                Button { session.showNadeau = true } label: { Label("Nadeaumatic", systemImage: "shippingbox") }
                    .help("Make a packaging box in Nadeaumatic")
                Button { session.showGeneration = true } label: { Label("Draw with AI", systemImage: "sparkles") }.help("Describe artwork and generate editable vectors with your selected provider (⇧⌘G)")
                Divider()
                Button { session.undo() } label: { Image(systemName: "arrow.uturn.backward") }.disabled(!session.canUndo).help("Undo (⌘Z)")
                Button { session.redo() } label: { Image(systemName: "arrow.uturn.forward") }.disabled(!session.canRedo).help("Redo (⇧⌘Z)")
                Divider()
                Toggle(isOn: $session.grid) { Image(systemName: "square.grid.3x3") }.help("Show grid")
                Button { session.fit() } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }.help("Fit artboard (⌘0)").accessibilityLabel("Fit Artboard")
                Button { session.saveProject() } label: { Label("Save Project", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon) }
                    .disabled(session.savingProject)
                    .help("Save this editable Magdobe project (⌘S). Reopen it to keep editing objects and layers.")
                Button { session.showProductionSetup = true } label: { Label("Print", systemImage: "printer") }
                    .help("Check the artwork and save a print PDF")
                Menu {
                    ForEach(ExportFormat.allCases, id: \.self) { format in Button("Export \(format.rawValue.uppercased())…") { session.export(format) } }
                    Divider()
                    Button("Check and save a print PDF…") { session.showProductionSetup = true }
                } label: { Label("Export", systemImage: "square.and.arrow.up").labelStyle(.titleAndIcon) }.help("Export artwork as SVG, PDF or PNG, or prepare a printer-profile production PDF")
            }
        }
        .alert("Couldn’t complete the action", isPresented: Binding(get: { session.error != nil }, set: { if !$0 { session.error = nil } })) { Button("OK") { session.error = nil } } message: { Text(session.error ?? "") }
    }

    private static let tourSteps: [QuickTourStep] = [
        .init(title: "Draw on the canvas", detail: "Choose Pencil and drag across the white canvas. Use Rectangle or Ellipse to draw a shape the same way.", icon: "pencil.line"),
        .init(title: "Move it and make it yours", detail: "Choose the arrow and click what you drew. Drag it to move it, or change its color in Properties.", icon: "cursorarrow.rays"),
        .init(title: "Save your drawing", detail: "Choose Save Project to keep editing later. Use Export to share a PDF, SVG, or image.", icon: "square.and.arrow.down")
    ]
}

struct ToolRail: View {
    @ObservedObject var session: EditorSession
    var body: some View {
        VStack(spacing: 9) {
            ForEach(EditorTool.allCases) { tool in
                Button { session.selectTool(tool) } label: {
                    Image(systemName: tool.symbol).font(.system(size: 18)).frame(width: 38, height: 36)
                        .foregroundStyle(session.tool == tool ? PaperTexture.accent : .primary)
                        .background(session.tool == tool ? PaperTexture.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7))
                }.buttonStyle(.plain).help("\(tool.title) (\(tool.key.uppercased()))").accessibilityLabel(tool.title)
            }
            Divider().padding(.horizontal, 9)
            ZStack {
                RoundedRectangle(cornerRadius: 3).stroke(session.stroke.color, lineWidth: 3).frame(width: 22, height: 22).offset(x: 5, y: 5)
                RoundedRectangle(cornerRadius: 3).fill(session.fill.color).frame(width: 23, height: 23).overlay(RoundedRectangle(cornerRadius: 3).stroke(.background, lineWidth: 2)).offset(x: -4, y: -4)
            }.frame(height: 42).help("Current fill and stroke")
            Spacer()
        }.padding(.top, 13).frame(width: 58).background(PaperTexture.surface)
    }
}
