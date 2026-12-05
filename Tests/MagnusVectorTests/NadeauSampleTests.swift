import Foundation
import XCTest
@testable import MagnusVector

final class NadeauSampleTests: XCTestCase {
    func testSampleOpensOfflineWithLockedGeometryAndEditableArtwork() async throws {
        try await MainActor.run {
            let session = EditorSession(document: VectorDocument())
            try NadeauSample.load(in: session)
            let project = try session.document.project.validated()
            let job = try XCTUnwrap(project.nadeau)
            let fold = try XCTUnwrap(NadeauFoldMap.infer(in: project))
            let index = project.hierarchyIndex

            XCTAssertEqual(fold.pieces.count, 13)
            XCTAssertEqual(fold.faces[0].width / ProductionSpec.pointsPerMM, 70, accuracy: 0.001)
            XCTAssertEqual(fold.faces[0].height / ProductionSpec.pointsPerMM, 100, accuracy: 0.001)
            XCTAssertEqual(job.fingerprint, NadeauJob.hash(job.source))
            XCTAssertEqual(job.sourceName, "Aster-Postcards-Sample.svg")
            let svg = try XMLDocument(data: job.source)
            let sourcePaths = try svg.nodes(forXPath: "//*[local-name()='path']").compactMap { $0 as? XMLElement }
            let sourceRoles = sourcePaths.compactMap { $0.attribute(forName: "data-production-role")?.stringValue }
            XCTAssertEqual(sourceRoles.count, 14)
            XCTAssertEqual(sourceRoles.filter { $0 == "crease" }.count, 12)
            XCTAssertEqual(job.classifications.count, 14)
            XCTAssertTrue(job.classifications.keys.allSatisfy { index.locked.contains($0) })
            XCTAssertEqual(job.variants.count, 2)
            XCTAssertTrue(project.shapes.contains { $0.kind == .text && !index.hidden.contains($0.id) && index.canEdit($0.id) })
            XCTAssertFalse(job.reviewed)
            XCTAssertEqual(project.production?.supplierConfirmed, false)
            XCTAssertEqual(project.production?.bleedMM, 3)

            XCTAssertThrowsError(try NadeauSample.load(in: session))
            XCTAssertEqual(session.document.project, project)
            session.undo()
            XCTAssertNil(session.document.project.nadeau)
            XCTAssertTrue(session.document.project.shapes.isEmpty)

            try NadeauSample.load(in: session)
            XCTAssertEqual(session.document.project.nadeau?.source, job.source)
        }
    }
}
