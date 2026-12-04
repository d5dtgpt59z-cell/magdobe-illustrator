import AppKit
import XCTest
@testable import MagnusVector

final class NadeauSafetyTests: XCTestCase {
    private func rectanglePath(_ name: String, role: NadeauRole, rect: CGRect) -> NadeauIntake.Path {
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        return .init(name: name, role: role, anchors: corners.map(Anchor.init), closed: true, stroke_width: 0.25)
    }

    private func makeSession(glueRole: NadeauRole) throws -> EditorSession {
        let source = Data("<svg xmlns='http://www.w3.org/2000/svg'/>".utf8)
        let trim = CGRect(x: 10, y: 10, width: 280, height: 180)
        let glue = CGRect(x: 20, y: 30, width: 80, height: 50)
        let intake = NadeauIntake(format: "svg", width: 300, height: 200, trim: NadeauRect(trim),
                                 bleed: nil, units_explicit: true, page_count: 1, page_index: 0,
                                 sha256: NadeauJob.hash(source), warnings: [],
                                 paths: [rectanglePath("Supplier cut", role: .cut, rect: trim),
                                         rectanglePath("Supplier glue", role: glueRole, rect: glue)])
        let session = EditorSession(document: VectorDocument())
        try session.importNadeau(intake, source: source, name: "supplier.svg")
        return session
    }

    func testClassifyingAClosedGlueAreaCannotMakeAlreadyApprovedCopyUnprintable() throws {
        let session = try makeSession(glueRole: .unclassified)
        try session.lockNadeauCopy("Approved exact text", rect: CGRect(x: 24, y: 34, width: 73, height: 18),
                                   pointSize: 6)
        let previous = session.document.project
        let proposedGlue = try XCTUnwrap(previous.shapes.first { $0.name == "Supplier glue" })

        XCTAssertThrowsError(try session.classifyNadeau(proposedGlue.id, as: .glue)) { error in
            XCTAssertTrue(error.localizedDescription.lowercased().contains("approved copy"))
        }
        XCTAssertEqual(session.document.project, previous)
    }

    func testProductionSVGClipsPrintableObjectsButRetainsTheStructuralGluePath() throws {
        let session = try makeSession(glueRole: .glue)
        let design = NadeauPlan(name: "First", palette: ["#123456", "#FFFFFF", "#818181"], layout: "band",
                                motif: "blocks", typography: "sans", imagePrompt: "Unlettered product",
                                rationale: "Color and hierarchy study")
        try session.addNadeauDesigns([design], title: "Product", family: "Family", brief: "Brief", initialSKU: "A")
        session.edit("Confirm Structural Review") { $0.nadeau?.reviewed = true }
        let project = session.document.project
        let spec = try XCTUnwrap(project.production)
        let svg = try ProductionSVGExporter.data(project, spec: spec)
        let xml = try XMLDocument(data: svg)
        let clipAncestor = "ancestor::*[@clip-path='url(#nadeau_glue_0)']"

        let clip = try XCTUnwrap(xml.nodes(forXPath: "//*[@id='nadeau_glue_0']/*").first as? XMLElement)
        XCTAssertEqual(clip.attribute(forName: "clip-rule")?.stringValue, "evenodd")
        XCTAssertEqual(try xml.nodes(forXPath: "//*[@data-name='Base ink']/\(clipAncestor)").count, 1)
        XCTAssertEqual(try xml.nodes(forXPath: "//*[@data-name='Supplier glue']").count, 1)
        XCTAssertTrue(try xml.nodes(forXPath: "//*[@data-name='Supplier glue']/\(clipAncestor)").isEmpty)
    }
}
