import AppKit
import XCTest
@testable import MagnusVector

final class NadeauFoldTests: XCTestCase {
    private func carton() throws -> VectorProject {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "PressCheck-Carton", withExtension: "mvector",
                                                  subdirectory: "Fixtures"))
        return try JSONDecoder().decode(VectorProject.self, from: Data(contentsOf: file))
    }

    func testPressCheckCartonReusesMeasuredFacesAndHingeCoordinates() throws {
        let project = try carton(), before = project
        let fold = try XCTUnwrap(NadeauFoldMap.infer(in: project))
        XCTAssertEqual(fold.faces, [
            CGRect(x: 24, y: 45.75, width: 70, height: 100),
            CGRect(x: 94, y: 45.75, width: 25, height: 100),
            CGRect(x: 119, y: 45.75, width: 70, height: 100),
            CGRect(x: 189, y: 45.75, width: 25, height: 100)
        ])
        XCTAssertEqual(fold.outline, CGRect(x: 12, y: 12, width: 202, height: 167.5))
        XCTAssertEqual(fold.pieces.count, 13)
        let topLid = try XCTUnwrap(fold.pieces.first {
            if case .flap(top: true) = $0.kind { return $0.wall == 2 }
            return false
        })
        let topLip = try XCTUnwrap(fold.pieces.first {
            if case .lip(top: true) = $0.kind { return true }
            return false
        })
        XCTAssertEqual(topLid.hinge, CGPoint(x: 119, y: 45.75))
        XCTAssertEqual(topLip.hinge, CGPoint(x: 119, y: 20.75))
        XCTAssertEqual(topLip.outline.map(\.y).min(), 12)
        for piece in fold.pieces {
            let triangles = NadeauFoldMap.triangulate(piece.outline)
            XCTAssertEqual(triangles.count, (piece.outline.count - 2) * 3)
        }
        XCTAssertEqual(project, before)
    }

    func testMissingOrIncompatibleCreaseDoesNotInventFold() throws {
        var project = try carton()
        let creaseID = project.shapes[2].id
        project.removeNodes([creaseID])
        XCTAssertNil(NadeauFoldMap.infer(in: project))
        project = try carton()
        project.shapes[2].anchors[0].point.x += 1
        XCTAssertNil(NadeauFoldMap.infer(in: project))
    }
}
