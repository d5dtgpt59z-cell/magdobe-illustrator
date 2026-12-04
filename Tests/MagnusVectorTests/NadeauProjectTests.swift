import AppKit
import XCTest
@testable import MagnusVector

final class NadeauProjectTests: XCTestCase {
    private let source = Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)
    private let oldName = "Named before AI"

    private func makeSession() throws -> EditorSession {
        let rectangle = [CGPoint(x: 10, y: 10), CGPoint(x: 290, y: 10), CGPoint(x: 290, y: 190), CGPoint(x: 10, y: 190)]
        let intake = NadeauIntake(format: "svg", width: 300, height: 200,
            trim: NadeauRect(CGRect(x: 10, y: 10, width: 280, height: 180)),
            bleed: NadeauRect(CGRect(x: 0, y: 0, width: 300, height: 200)),
            units_explicit: true, page_count: 1, page_index: 0, sha256: NadeauJob.hash(source), warnings: [],
            paths: [.init(name: "Supplier cut", role: .cut, anchors: rectangle.map(Anchor.init), closed: true, stroke_width: 0.4),
                    .init(name: "Unnamed", role: .unclassified, anchors: [.init(.zero), .init(CGPoint(x: 17, y: 10))],
                          closed: false, stroke_width: 0.2)])
        let session = EditorSession(document: VectorDocument())
        try session.importNadeau(intake, source: source, name: "supplier.svg")
        return session
    }

    private func plan(_ name: String, layout: String = "band") -> NadeauPlan {
        NadeauPlan(name: name, palette: ["#1C2840", "#FEF1E2", "#DC8A28"], layout: layout, motif: "blocks",
                   typography: "serif", imagePrompt: "Unlettered shape", rationale: "Visual direction")
    }

    func testStructuralPathsResistNativeEditingAndReviewGatesPhysicalExport() throws {
        let session = try makeSession()
        let initial = session.document.project
        let guide = try XCTUnwrap(initial.nadeau?.guideLayer)
        let original = try XCTUnwrap(initial.shapes.first)
        session.selectFromLayers([guide, original.id])
        session.toggleNode(guide, visibility: false)
        session.toggleNode(guide, visibility: true)
        session.deleteSelection()
        session.modifySelection("Move") { $0.translate(CGSize(width: 80, height: 47)) }
        XCTAssertEqual(session.document.project, initial)
        try session.addNadeauDesigns([plan("First")], title: oldName, family: "Test Family", brief: "Brief", initialSKU: "A")
        let spec = try XCTUnwrap(session.document.project.production)
        XCTAssertThrowsError(try spec.layout(for: session.document.project))
        let unresolved = try XCTUnwrap(initial.nadeau?.classifications.first(where: { $0.value == .unclassified })?.key)
        try session.classifyNadeau(unresolved, as: .crease)
        session.edit("Confirm for test") { $0.nadeau?.reviewed = true }
        let ready = session.document.project
        XCTAssertEqual(ready.shapes.first(where: { $0.id == original.id }), original)
        XCTAssertEqual(try spec.layout(for: ready).scale, 1)
        let draft = try ProductionPDFDraftExporter.draft(ready, spec: spec)
        XCTAssertFalse(draft.includedObjectIDs.contains(original.id))
        XCTAssertEqual(draft.omittedObjectIDs.contains(unresolved), true)
        let renderedPDF = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: draft.data as CFData))))
        let trim = try XCTUnwrap(renderedPDF.page(at: 1)).getBoxRect(.trimBox)
        XCTAssertEqual(trim.width, 280, accuracy: 0.001)
        XCTAssertEqual(trim.height, 180, accuracy: 0.001)
        var wrong = spec
        wrong.trimWidthMM += 1
        XCTAssertThrowsError(try ProductionPDFDraftExporter.draft(ready, spec: wrong))
    }

    func testJuniperTitleFitsInEachGeneratedTypeface() throws {
        let panel = NadeauRect(CGRect(x: 20, y: 20, width: 198.4, height: 283.5))
        let session = try makeSession()
        var project = session.document.project
        project.nadeau?.frontPanel = panel
        let job = try XCTUnwrap(project.nadeau)
        for style in VectorTypeface.allCases {
            for arrangement in ["centered", "stacked", "band", "split"] {
                let direction = NadeauPlan(name: "Title fit", palette: ["#1C2840", "#FEF1E2", "#DC8A28"],
                    layout: arrangement, motif: "frame", typography: style.rawValue, imagePrompt: "", rationale: "")
                let design = try NadeauArtwork.build(direction, title: "JUNIPER", job: job,
                    canvas: CGRect(x: 0, y: 0, width: 300, height: 320))
                let label = try XCTUnwrap(design.shapes.first { $0.id == design.titleID })
                let layout = SVGTextLayout(label)
                XCTAssertEqual(layout.lines.map(\.text), ["JUNIPER"], style.rawValue)
                let outline = try layout.outline().boundingBoxOfPath
                XCTAssertTrue(label.bounds.contains(outline), "\(style.rawValue) \(arrangement): \(outline) outside \(label.bounds)")
            }
        }
    }

    func testStandaloneMagdobeArtworkImportsAtFullScaleWithoutChangingTheSourceOrDieline() throws {
        let session = try makeSession()
        try session.addNadeauDesigns([plan("Active")], title: oldName, family: "Test", brief: "Brief", initialSKU: "A")
        let previous = session.document.project
        let visible = NadeauArtwork.rectangle("Imported racing stripe", CGRect(x: 17, y: 30, width: 28, height: 83), .ink)
        var hidden = visible
        hidden.id = UUID(); hidden.visible = false; hidden.name = "Hidden sketch"
        let source = VectorProject(width: previous.width, height: previous.height, shapes: [visible, hidden])
        let original = try JSONEncoder().encode(source)
        try session.placeNadeauArtwork(source, name: "Magdobe artwork", placement: .fullBlank)
        let next = session.document.project
        let new = try XCTUnwrap(next.shapes.first { $0.name == visible.name })
        XCTAssertNotEqual(new.id, visible.id)
        XCTAssertEqual(new.bounds, visible.bounds)
        XCTAssertFalse(next.shapes.contains { $0.name == hidden.name })
        XCTAssertEqual(next.nadeau?.source, previous.nadeau?.source)
        XCTAssertEqual(next.shapes.filter { previous.nadeau?.classifications[$0.id] != nil },
                       previous.shapes.filter { previous.nadeau?.classifications[$0.id] != nil })
        XCTAssertEqual(try JSONDecoder().decode(VectorProject.self, from: original), source)
        session.undo()
        XCTAssertEqual(session.document.project, previous)
    }

    func testFourEditableVariationsAndSKUSpecificCopySurviveProjectRoundTrip() throws {
        let session = try makeSession()
        let plans = ["One", "Two", "Three", "Four"].map { plan($0) }
        try session.addNadeauDesigns(plans, title: oldName, family: "Test Family", brief: "Brief", initialSKU: "A")
        let first = try XCTUnwrap(session.document.project.nadeau?.selected)
        XCTAssertEqual(session.document.project.nadeau?.variants.count, 4)
        XCTAssertEqual(session.document.hierarchyIndex.variantRoots.count, 4)
        let approved = "Ingredients as supplied.\nStore in a cool place."
        try session.lockNadeauCopy(approved, rect: CGRect(x: 15, y: 130, width: 100, height: 30), pointSize: 6, sku: "A")
        XCTAssertThrowsError(try session.lockNadeauCopy("A conflict", rect: CGRect(x: 15, y: 130, width: 100, height: 30), pointSize: 6))
        XCTAssertThrowsError(try session.lockNadeauCopy(String(repeating: "Approved ", count: 30),
            rect: CGRect(x: 120, y: 140, width: 20, height: 12), pointSize: 9))
        try session.duplicateNadeauSKU(sku: "B", title: "Exact SKU B")
        let project = session.document.project
        let copy = try XCTUnwrap(project.shapes.first { $0.text == approved })
        let skuB = try XCTUnwrap(project.nadeau?.selected)
        let a = project.nadeauSnapshot(for: first, guides: false)
        let b = project.nadeauSnapshot(for: skuB, guides: false)
        XCTAssertFalse(a.hierarchyIndex.hidden.contains(copy.id))
        XCTAssertTrue(b.hierarchyIndex.hidden.contains(copy.id))
        XCTAssertTrue(project.hierarchyIndex.locked.contains(copy.id))
        XCTAssertTrue(b.shapes.contains { $0.text == "Exact SKU B" && !b.hierarchyIndex.hidden.contains($0.id) })
        XCTAssertFalse(b.shapes.contains { $0.text == oldName && !b.hierarchyIndex.hidden.contains($0.id) })
        let deserialized = try JSONDecoder().decode(VectorProject.self, from: JSONEncoder().encode(project)).validated()
        XCTAssertEqual(deserialized, project)
        XCTAssertEqual(deserialized.nadeau?.source, source)
    }
}
