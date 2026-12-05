import AppKit

@MainActor
enum NadeauSample {
    static func load(in session: EditorSession) throws {
        guard session.document.project.nadeau == nil, session.document.project.shapes.isEmpty else {
            throw NadeauError.message("Open a new Magdobe document to try the sample box.")
        }

        var spec = ProductionSpec()
        spec.workflow = .packaging
        spec.name = "Aster Postcards Sample"
        spec.trimWidthMM = 202
        spec.trimHeightMM = 167.5
        spec.bleedMM = 3
        spec.safeMM = 3
        spec.expectedRoles = [.cut, .crease, .glue]
        spec.specSource = "Built-in PressCheck straight-tuck study"
        spec.printerNotes = "Practice artwork and structure. Obtain a supplier dieline for production."

        let paths = samplePaths()
        let source = try sourceSVG(paths: paths, spec: spec)
        let unit = ProductionSpec.pointsPerMM
        let intake = NadeauIntake(format: "svg",
                                  width: spec.bleedWidthMM * unit, height: spec.bleedHeightMM * unit,
                                  trim: NadeauRect(CGRect(x: spec.bleedMM * unit, y: spec.bleedMM * unit,
                                                       width: spec.trimWidthMM * unit, height: spec.trimHeightMM * unit)),
                                  bleed: NadeauRect(CGRect(x: 0, y: 0, width: spec.bleedWidthMM * unit,
                                                        height: spec.bleedHeightMM * unit)),
                                  units_explicit: true, page_count: 1, page_index: 0,
                                  sha256: NadeauJob.hash(source),
                                  warnings: ["Built-in practice carton with nominal 70 × 100 × 25 mm fold-line dimensions. Supplier tooling and fit are unverified."],
                                  paths: paths.map { path in
                                      .init(name: path.name, role: path.role, anchors: path.points.map {
                                          Anchor(CGPoint(x: $0.x * unit, y: $0.y * unit))
                                      }, closed: path.closed, stroke_width: path.stroke * unit)
                                  })

        // Prepare all parts before replacing the canvas, so the sample is a single undoable action.
        let staging = EditorSession(document: VectorDocument())
        try staging.importNadeau(intake, source: source, name: "Aster-Postcards-Sample.svg")
        try staging.applyProductionSpec(spec)
        let plans = [
            NadeauPlan(name: "Evening Bloom", palette: ["#1F2541", "#FFF0DA", "#E990AD"], layout: "band",
                       motif: "orbit", typography: "serif",
                       imagePrompt: "An unlettered evening botanical illustration in violet and pale pink.",
                       rationale: "Pink accents and a warm title on deep violet."),
            NadeauPlan(name: "Daybreak", palette: ["#EAB672", "#271E2A", "#A23052"], layout: "split",
                       motif: "blocks", typography: "sans",
                       imagePrompt: "An unlettered geometric botanical illustration in marigold and plum.",
                       rationale: "Warm stock color with a plum title and bold geometric artwork.")
        ]
        try staging.addNadeauDesigns(plans, title: "Aster Postcards", family: "Aster Postcards",
                                     brief: "A fictional postcard-box project for trying the packaging workspace.",
                                     initialSKU: "")
        var project = staging.document.project
        guard let fold = NadeauFoldMap.infer(in: project), let job = project.nadeau,
              let active = job.selected else { throw NadeauError.invalidProject }
        for variant in job.variants {
            let palette = variant.plan.palette.compactMap(VectorColor.init(nadeauHex:))
            guard palette.count == 3 else { throw NadeauError.invalidProject }
            let cards = fold.faces.dropFirst().map { panel in
                let frame = panel.insetBy(dx: unit * 2.5, dy: unit * 3)
                let rule = CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: 1.6 * unit)
                let title = CGRect(x: frame.minX, y: rule.maxY + 2 * unit,
                                   width: frame.width, height: 19 * unit)
                return [
                    NadeauArtwork.rectangle("Panel accent", rule, palette[2]),
                    NadeauArtwork.fittedTitle(NadeauArtwork.text("Panel title", "Aster",
                        rect: title, color: palette[1], size: 13, face: .serif))
                ]
            }
            project.appendShapes(cards.flatMap { $0 }, to: variant.id)
        }
        try session.setNadeauProject(project, action: "Try Sample Box")
        try session.selectNadeau(active)
        session.fit()
    }

    private struct SamplePath {
        var name: String
        var role: NadeauRole
        var points: [CGPoint]
        var closed = false
        var stroke = 0.2
    }

    /// The fixed geometry is from the checked-in PressCheck carton fixture. Offset the
    /// fixture into a page with a symmetric 3 mm bleed and omit its reference captions.
    private static func samplePaths() -> [SamplePath] {
        func shifted(_ pairs: [(Double, Double)]) -> [CGPoint] {
            pairs.map { CGPoint(x: $0.0 - 9, y: $0.1 - 9) }
        }
        let cut: [(Double, Double)] = [
            (24, 45.75), (94, 45.75), (94.8, 45.75), (94.8, 30), (97.8, 27), (115.2, 27),
            (118.2, 30), (118.2, 45.75), (119, 45.75), (119.8, 45.75), (119.8, 20.75), (122.8, 12),
            (185.2, 12), (188.2, 20.75), (188.2, 45.75), (189, 45.75), (189.8, 45.75), (189.8, 30),
            (192.8, 27), (210.2, 27), (213.2, 30), (213.2, 45.75), (214, 45.75), (214, 145.75),
            (213.2, 145.75), (213.2, 161.5), (210.2, 164.5), (192.8, 164.5), (189.8, 161.5),
            (189.8, 145.75), (189, 145.75), (188.2, 145.75), (188.2, 170.75), (185.2, 179.5),
            (122.8, 179.5), (119.8, 170.75), (119.8, 145.75), (119, 145.75), (118.2, 145.75),
            (118.2, 161.5), (115.2, 164.5), (97.8, 164.5), (94.8, 161.5), (94.8, 145.75),
            (94, 145.75), (24, 145.75), (12, 142.75), (12, 48.75)
        ]
        let crease: [[(Double, Double)]] = [
            [(24, 45.75), (24, 145.75)], [(94, 45.75), (94, 145.75)], [(119, 45.75), (119, 145.75)],
            [(189, 45.75), (189, 145.75)], [(94.8, 45.75), (118.2, 45.75)], [(94.8, 145.75), (118.2, 145.75)],
            [(119.8, 45.75), (188.2, 45.75)], [(119.8, 145.75), (188.2, 145.75)],
            [(189.8, 45.75), (213.2, 45.75)], [(189.8, 145.75), (213.2, 145.75)],
            [(119.8, 20.75), (188.2, 20.75)], [(119.8, 170.75), (188.2, 170.75)]
        ]
        let glue: [(Double, Double)] = [(24, 45.75), (12, 48.75), (12, 142.75), (24, 145.75)]
        return [SamplePath(name: "Cut outline", role: .cut, points: shifted(cut), closed: true, stroke: 0.25)]
            + crease.enumerated().map {
                SamplePath(name: "Crease \($0.offset + 1)", role: .crease, points: shifted($0.element))
            }
            + [SamplePath(name: "Glue guide", role: .glue, points: shifted(glue), closed: true)]
    }

    private static func sourceSVG(paths: [SamplePath], spec: ProductionSpec) throws -> Data {
        let number = SVGExporter.number
        let width = number(spec.bleedWidthMM), height = number(spec.bleedHeightMM)
        let fields = SVGExporter.escape(String(decoding: try spec.jobData(), as: UTF8.self))
        let geometry = paths.enumerated().map { offset, path in
            let coordinates = path.points.map { "\(number($0.x)),\(number($0.y))" }.joined(separator: " L ")
            let commands = "M " + coordinates + (path.closed ? " Z" : "")
            return """
                <path id="sample-\(offset)" data-production-role="\(path.role.rawValue)" d="\(commands)" fill="none" stroke="\(path.role.ink.hex)" stroke-width="\(number(path.stroke))"><title>\(SVGExporter.escape(path.name))</title></path>
                """
        }.joined(separator: "\n")
        return Data("""
            <svg xmlns="http://www.w3.org/2000/svg" width="\(width)mm" height="\(height)mm" viewBox="0 0 \(width) \(height)" data-structure-status="prototype_unverified">
            <title>Aster Postcards Practice Dieline</title>
            <desc>Built-in unverified straight-tuck carton for the packaging editor.</desc>
            <metadata id="magdobe-production-job">\(fields)</metadata>
            \(geometry)
            </svg>
            """.utf8)
    }
}
