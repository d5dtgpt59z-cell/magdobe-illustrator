import AppKit

enum NadeauArtwork {
    static func build(_ plan: NadeauPlan, title: String, job: NadeauJob, canvas: CGRect) throws -> (shapes: [VectorShape], titleID: UUID) {
        let colors = plan.palette.compactMap(VectorColor.init(nadeauHex:))
        guard colors.count == 3 else { throw NadeauError.message("The selected provider returned an invalid color palette.") }
        let panel = job.artworkRect
        let inset = min(panel.width, panel.height) * 0.09
        let inner = panel.insetBy(dx: inset, dy: inset)
        let bg = colors[0], ink = colors[1], accent = colors[2]
        var shapes = [rectangle("Base ink", canvas, bg)]
        func add(_ name: String, _ rect: CGRect, _ color: VectorColor, ellipse: Bool = false) {
            shapes.append(VectorShape(name: name, kind: ellipse ? .ellipse : .rectangle, x: rect.minX, y: rect.minY,
                                      width: rect.width, height: rect.height, fill: color, stroke: nil))
        }
        let w = inner.width, h = inner.height
        func area(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect {
            CGRect(x: inner.minX + x * w, y: inner.minY + y * h, width: width * w, height: height * h)
        }
        switch plan.motif {
        case "frame":
            var frame = rectangle("Border", area(0, 0, 1, 1), nil)
            frame.stroke = accent; frame.strokeWidth = min(w, h) * 0.019
            shapes.append(frame)
        case "stripes":
            for index in 0..<5 { add("Stripe \(index + 1)", area(0.07 + Double(index) * 0.18, 0.64, 0.08, 0.27), accent) }
        case "orbit":
            for (index, radius) in [0.34, 0.24, 0.14].enumerated() {
                let size = radius * min(w, h)
                let rect = CGRect(x: inner.midX - size / 2 + Double(index) * size / 2, y: inner.minY + h * 0.62, width: size, height: size)
                add("Orbital element \(index + 1)", rect, index == 1 ? ink : accent, ellipse: true)
            }
        case "checker":
            for row in 0..<3 {
                for column in 0..<6 where (row + column).isMultiple(of: 2) {
                    add("Grid tile", area(Double(column) / 6, 0.68 + Double(row) * 0.083, 1 / 6, 0.083), accent)
                }
            }
        case "blocks":
            add("Tall accent block", area(0.06, 0.61, 0.36, 0.28), accent)
            add("Short accent block", area(0.46, 0.72, 0.48, 0.17), ink)
        default: break
        }
        let titleRect: CGRect
        switch plan.layout {
        case "centered": titleRect = area(0.06, 0.26, 0.88, 0.40)
        case "band":
            add("Header band", area(0.05, 0.06, 0.90, 0.025), accent)
            titleRect = area(0.05, 0.14, 0.90, 0.43)
        case "split":
            add("Side rail", area(0.01, 0.10, 0.03, 0.49), accent)
            titleRect = area(0.12, 0.11, 0.85, 0.43)
        default: titleRect = area(0.04, 0.12, 0.90, 0.44)
        }
        let headline = fittedTitle(text("Product name", title, rect: titleRect, color: ink,
                            size: min(60, max(4, min(titleRect.width / 4, titleRect.height / 2.8))),
                            face: VectorTypeface(rawValue: plan.typography) ?? .sans))
        shapes.append(headline)
        return (shapes, headline.id)
    }

    static func fittedTitle(_ original: VectorShape) -> VectorShape {
        var shape = original
        let lines = shape.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let lineWidths = lines.map { (String($0) as NSString).size(withAttributes: [.font: shape.font]).width }
        // Keep the same right-side breathing room in TextKit and on the canvas.
        let textWidth = shape.textDrawingBounds.width * 0.92
        if let widest = lineWidths.max(), widest > textWidth {
            shape.fontSize = max(1, shape.fontSize * textWidth / widest)
        }
        for _ in 0..<12 {
            let layout = SVGTextLayout(shape)
            let extraLine = layout.lines.count > lines.count
            let outline = try? layout.outline().boundingBoxOfPath
            let escapesBox = outline.map { !$0.isNull && !shape.bounds.insetBy(dx: -0.3, dy: -0.3).contains($0) } ?? false
            guard (extraLine || escapesBox), shape.fontSize > 1 else { break }
            shape.fontSize = max(1, shape.fontSize * 0.88)
        }
        return shape
    }

    static func rectangle(_ name: String, _ rect: CGRect, _ fill: VectorColor?) -> VectorShape {
        VectorShape(name: name, kind: .rectangle, x: rect.minX, y: rect.minY, width: rect.width,
                    height: rect.height, fill: fill, stroke: nil)
    }

    static func text(_ name: String, _ value: String, rect: CGRect, color: VectorColor, size: Double,
                     face: VectorTypeface = .sans) -> VectorShape {
        VectorShape(name: name, kind: .text, x: rect.minX, y: rect.minY, width: rect.width,
                    height: rect.height, fill: color, stroke: nil, text: value, fontSize: size, typeface: face)
    }

    static func image(_ data: Data, name: String, in panel: CGRect) throws -> VectorShape {
        guard let image = VectorImageAsset.image(data) else { throw NadeauError.message("The image could not be placed.") }
        let box = panel.insetBy(dx: panel.width * 0.08, dy: panel.height * 0.06)
        let target = CGRect(x: box.minX, y: box.midY, width: box.width, height: box.height / 2)
        let scale = min(target.width / Double(image.width), target.height / Double(image.height))
        let width = Double(image.width) * scale, height = Double(image.height) * scale
        return VectorShape(name: name, kind: .image, x: target.midX - width / 2, y: target.midY - height / 2,
                           width: width, height: height, fill: nil, stroke: nil, imagePNG: data)
    }
}
