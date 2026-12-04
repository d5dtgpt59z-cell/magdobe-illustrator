import CoreGraphics
import Foundation

/// Recognizes the four-wall straight-tuck topology used by PressCheck's carton study.
/// Every visible piece comes from the source cut contour and its classified crease axes.
struct NadeauFoldMap {
    struct Piece {
        enum Kind {
            case wall
            case glue
            case flap(top: Bool)
            case lip(top: Bool)
        }
        let wall: Int
        let kind: Kind
        let outline: [CGPoint]
        let hinge: CGPoint
    }

    let faces: [CGRect]
    let outline: CGRect
    let pieces: [Piece]

    private struct Line {
        let x: ClosedRange<Double>
        let y: ClosedRange<Double>

        init?(_ shape: VectorShape) {
            guard shape.kind == .path, !shape.closed, shape.contours.count == 1,
                  shape.anchors.count == 2,
                  shape.anchors.allSatisfy({ $0.incoming == nil && $0.outgoing == nil })
            else { return nil }
            let a = shape.anchors[0].point, b = shape.anchors[1].point
            x = min(a.x, b.x)...max(a.x, b.x)
            y = min(a.y, b.y)...max(a.y, b.y)
        }
        var width: Double { x.upperBound - x.lowerBound }
        var height: Double { y.upperBound - y.lowerBound }
        var centerX: Double { (x.lowerBound + x.upperBound) / 2 }
        var centerY: Double { (y.lowerBound + y.upperBound) / 2 }
    }

    static func infer(in project: VectorProject) -> NadeauFoldMap? {
        let roles = project.hierarchyIndex.productionRoles
        let cuts = project.shapes.filter { roles[$0.id] == .cut }
        let folds = project.shapes.filter { roles[$0.id] == .crease }
        let glues = project.shapes.filter { roles[$0.id] == .glue }
        guard cuts.count == 1, folds.count == 12, glues.count == 1,
              let cut = cuts.first, cut.kind == .path, cut.closed, cut.contours.count == 1,
              (8...128).contains(cut.anchors.count),
              cut.anchors.allSatisfy({ $0.incoming == nil && $0.outgoing == nil })
        else { return nil }
        let geometry = cut.cgPath
        let outline = geometry.boundingBoxOfPath
        guard !outline.isEmpty else { return nil }
        let tolerance = max(outline.width, outline.height) * 0.0002
        let lines = folds.compactMap(Line.init)
        guard lines.count == folds.count else { return nil }
        let vertical = lines.filter { $0.width <= tolerance && $0.height > tolerance }.sorted { $0.centerX < $1.centerX }
        let horizontal = lines.filter { $0.height <= tolerance && $0.width > tolerance }
        guard vertical.count == 4, horizontal.count == 8, let first = vertical.first else { return nil }

        let top = first.y.lowerBound, bottom = first.y.upperBound
        guard vertical.allSatisfy({ abs($0.y.lowerBound - top) <= tolerance && abs($0.y.upperBound - bottom) <= tolerance })
        else { return nil }
        let x = vertical.map(\.centerX) + [outline.maxX]
        let faces = (0..<4).map { CGRect(x: x[$0], y: top, width: x[$0 + 1] - x[$0], height: bottom - top) }
        guard (0..<4).allSatisfy({ x[$0 + 1] - x[$0] > tolerance }),
              abs(faces[0].width - faces[2].width) <= tolerance,
              abs(faces[1].width - faces[3].width) <= tolerance,
              faces.allSatisfy({ panel in
                  let inset = panel.insetBy(dx: tolerance * 2, dy: tolerance * 2)
                  return corners(inset).allSatisfy { geometry.contains($0) }
              })
        else { return nil }

        let glue = glues[0].bounds
        guard (glues[0].closed || glues[0].kind == .rectangle),
              glue.width > tolerance, glue.width + tolerance < faces[3].width,
              abs(glue.maxX - x[0]) <= tolerance, abs(glue.minX - outline.minX) <= tolerance,
              abs(glue.minY - top) <= tolerance, abs(glue.maxY - bottom) <= tolerance
        else { return nil }

        let polygon = cut.anchors.map(\.point.cg)
        var pieces = faces.enumerated().map { i, face in
            Piece(wall: i, kind: .wall, outline: corners(face), hinge: face.origin)
        }
        let glueOutline = clipped(polygon, to: glue, tolerance: tolerance)
        guard triangulate(glueOutline).count >= 3 else { return nil }
        pieces.append(Piece(wall: 0, kind: .glue, outline: glueOutline, hinge: faces[0].origin))

        for isTop in [true, false] {
            let y = isTop ? top : bottom
            for wall in 1...3 {
                let face = faces[wall]
                let candidates = horizontal.filter { line in
                    line.x.lowerBound >= face.minX - tolerance && line.x.upperBound <= face.maxX + tolerance
                        && line.width > face.width * 0.45
                }
                let onEdge = candidates.filter { abs($0.centerY - y) <= tolerance }
                guard onEdge.count == 1, let fold = onEdge.first else { return nil }

                let offEdge = candidates.filter { isTop ? $0.centerY < y - tolerance : $0.centerY > y + tolerance }
                guard offEdge.count == (wall == 2 ? 1 : 0) else { return nil }

                let outside = isTop ? outline.minY : outline.maxY
                let end = offEdge.first?.centerY ?? outside
                let flapRect = strip(x: fold.x, a: y, b: end)
                let flap = clipped(polygon, to: flapRect, tolerance: tolerance)
                guard triangulate(flap).count >= 3 else { return nil }
                pieces.append(Piece(wall: wall, kind: .flap(top: isTop), outline: flap,
                                    hinge: CGPoint(x: face.minX, y: fold.centerY)))

                if let lip = offEdge.first {
                    guard abs(abs(lip.centerY - y) - faces[1].width) <= tolerance,
                          abs(lip.x.lowerBound - fold.x.lowerBound) <= tolerance,
                          abs(lip.x.upperBound - fold.x.upperBound) <= tolerance
                    else { return nil }
                    let lipOutline = clipped(polygon, to: strip(x: lip.x, a: end, b: outside), tolerance: tolerance)
                    guard triangulate(lipOutline).count >= 3 else { return nil }
                    pieces.append(Piece(wall: wall, kind: .lip(top: isTop), outline: lipOutline,
                                        hinge: CGPoint(x: face.minX, y: lip.centerY)))
                }
            }
        }
        return NadeauFoldMap(faces: faces, outline: outline, pieces: pieces)
    }

    private static func corners(_ rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
    }

    private static func strip(x: ClosedRange<Double>, a: Double, b: Double) -> CGRect {
        CGRect(x: x.lowerBound, y: min(a, b), width: x.upperBound - x.lowerBound, height: abs(a - b))
    }

    private static func clipped(_ polygon: [CGPoint], to rect: CGRect, tolerance: Double) -> [CGPoint] {
        let boundaries: [(KeyPath<CGPoint, CGFloat>, CGFloat, Bool)] = [
            (\.x, rect.minX, true), (\.x, rect.maxX, false), (\.y, rect.minY, true), (\.y, rect.maxY, false)
        ]
        var result = polygon
        for (axis, value, keepGreater) in boundaries {
            guard var a = result.last else { return [] }
            var clipped: [CGPoint] = []
            let contains: (CGPoint) -> Bool = { keepGreater ? $0[keyPath: axis] >= value : $0[keyPath: axis] <= value }
            for b in result {
                if contains(a) != contains(b) {
                    let fraction = (value - a[keyPath: axis]) / (b[keyPath: axis] - a[keyPath: axis])
                    clipped.append(CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction))
                }
                if contains(b) { clipped.append(b) }
                a = b
            }
            result = clipped
        }
        var unique: [CGPoint] = []
        func near(_ a: CGPoint, _ b: CGPoint) -> Bool {
            hypot(a.x - b.x, a.y - b.y) < tolerance * 0.05
        }
        for point in result where unique.last.map({ !near($0, point) }) ?? true { unique.append(point) }
        if let first = unique.first, let last = unique.last, near(first, last) { unique.removeLast() }
        return unique
    }

    /// Ear clipping keeps beveled carton stock within its real cut contour.
    static func triangulate(_ polygon: [CGPoint]) -> [Int32] {
        guard polygon.count >= 3 else { return [] }
        func cross(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint) -> Double {
            (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
        }
        let area = polygon.indices.reduce(0.0) { sum, index in
            let a = polygon[index], b = polygon[(index + 1) % polygon.count]
            return sum + a.x * b.y - b.x * a.y
        }
        let direction = area > 0 ? 1.0 : -1.0
        var remaining = Array(polygon.indices)
        var triangles: [Int32] = []
        while remaining.count > 2 {
            var ear: Int?
            for i in remaining.indices {
                let a = remaining[(i + remaining.count - 1) % remaining.count]
                let b = remaining[i], c = remaining[(i + 1) % remaining.count]
                guard cross(polygon[a], polygon[b], polygon[c]) * direction > 1e-10 else { continue }
                let crowded = remaining.contains { p in
                    p != a && p != b && p != c
                        && cross(polygon[a], polygon[b], polygon[p]) * direction >= -1e-10
                        && cross(polygon[b], polygon[c], polygon[p]) * direction >= -1e-10
                        && cross(polygon[c], polygon[a], polygon[p]) * direction >= -1e-10
                }
                if !crowded {
                    let order = direction < 0 ? [a, b, c] : [c, b, a]
                    triangles.append(contentsOf: order.map(Int32.init))
                    ear = i
                    break
                }
            }
            guard let ear else { return [] }
            remaining.remove(at: ear)
        }
        return triangles
    }
}
