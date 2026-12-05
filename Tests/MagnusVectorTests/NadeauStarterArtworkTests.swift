import AppKit
import XCTest
@testable import MagnusVector

final class NadeauStarterArtworkTests: XCTestCase {
    func testPlacingStandaloneArtworkStartsOneEditableDesignAndUndoesAtomically() throws {
        let session = try boxWithoutArtwork()
        let original = session.document.project
        let ink = VectorShape(name: "Print motif", kind: .ellipse, x: 10, y: 20, width: 40, height: 30)
        var hidden = ink
        hidden.id = UUID()
        hidden.name = "Hidden sketch"
        hidden.visible = false
        let standalone = VectorProject(width: 100, height: 100, shapes: [ink, hidden])

        try session.placeNadeauArtwork(standalone, name: "First artwork", startDesign: true)

        let imported = try session.document.project.validated()
        let job = try XCTUnwrap(imported.nadeau)
        let variant = try XCTUnwrap(job.variants.first)
        XCTAssertEqual(job.variants.count, 1)
        XCTAssertEqual(job.selected, variant.id)
        XCTAssertEqual(variant.name, "First artwork")
        XCTAssertEqual(job.source, original.nadeau?.source)
        XCTAssertEqual(job.classifications, original.nadeau?.classifications)
        XCTAssertTrue(job.classifications.keys.allSatisfy { imported.hierarchyIndex.locked.contains($0) })
        let placed = try XCTUnwrap(imported.shapes.first { $0.name == ink.name })
        let placement = imported.hierarchyIndex
        XCTAssertEqual(placed.kind, .ellipse)
        XCTAssertNotEqual(placed.id, ink.id)
        XCTAssertTrue(placement.ancestors(of: placed.id).contains(variant.id))
        XCTAssertEqual(placement.productionRoles[placed.id], .artwork)
        XCTAssertTrue(placement.canEdit(placed.id))
        XCTAssertTrue(job.artworkRect.contains(placed.bounds))
        XCTAssertFalse(imported.shapes.contains { $0.name == hidden.name })

        session.undo()
        XCTAssertEqual(session.document.project, original)
    }

    func testRejectingEmptyOrInvalidArtworkDoesNotStartADesign() throws {
        let session = try boxWithoutArtwork()
        let original = session.document.project
        let revision = session.document.revision
        let hidden = VectorShape(name: "Hidden source", kind: .rectangle, visible: false)
        let invalid = VectorShape(name: "Invalid geometry", kind: .rectangle, width: -1)
        let sources = [VectorProject(), VectorProject(shapes: [hidden]), VectorProject(shapes: [invalid]), original]

        for source in sources {
            XCTAssertThrowsError(try session.placeNadeauArtwork(source, name: "Rejected", startDesign: true))
            XCTAssertEqual(session.document.project, original)
            XCTAssertEqual(session.document.revision, revision)
        }
    }

    private func boxWithoutArtwork() throws -> EditorSession {
        let source = Data("""
            <svg xmlns="http://www.w3.org/2000/svg" width="200pt" height="150pt" viewBox="0 0 200 150">
            <path data-production-role="cut" d="M10 10 H190 V140 H10 Z"/>
            </svg>
            """.utf8)
        let corners = [CGPoint(x: 10, y: 10), CGPoint(x: 190, y: 10),
                       CGPoint(x: 190, y: 140), CGPoint(x: 10, y: 140)]
        let intake = NadeauIntake(format: "svg", width: 200, height: 150,
                                 trim: nil, bleed: nil, units_explicit: true, page_count: 1, page_index: 0,
                                 sha256: NadeauJob.hash(source), warnings: [],
                                 paths: [.init(name: "Cut outline", role: .cut, anchors: corners.map(Anchor.init),
                                               closed: true, stroke_width: 0.25)])
        let session = EditorSession(document: VectorDocument())
        try session.importNadeau(intake, source: source, name: "test-box.svg")
        return session
    }
}
