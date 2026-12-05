import AppKit
import CryptoKit

struct NadeauRect: Codable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        x = rect.minX; y = rect.minY; width = rect.width; height = rect.height
    }
    var frame: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    var valid: Bool { [x, y, width, height].allSatisfy(\.isFinite) && width > 0 && height > 0 }
}

enum NadeauRole: String, Codable, CaseIterable, Identifiable {
    case cut, crease, perforation, glue, bleed, registration, unclassified, reference
    var id: Self { self }
    var label: String {
        switch self {
        case .crease: "Fold / crease"
        case .unclassified: "Needs review"
        default: rawValue.capitalized
        }
    }
    var production: ProductionRole {
        switch self {
        case .cut: .cut
        case .crease: .crease
        case .perforation: .perforation
        case .glue: .glue
        case .registration: .registration
        default: .legend
        }
    }
    var ink: VectorColor {
        switch self {
        case .cut: .init(red: 0.81, green: 0.13, blue: 0.27)
        case .crease: .init(red: 0.11, green: 0.43, blue: 0.70)
        case .glue: .init(red: 0.12, green: 0.58, blue: 0.34)
        case .bleed: .violet
        default: .init(red: 0.43, green: 0.40, blue: 0.44)
        }
    }
}

struct NadeauIntake: Decodable {
    struct Path: Decodable {
        let name: String
        let role: NadeauRole
        let anchors: [Anchor]
        let closed: Bool
        let stroke_width: Double
    }

    let format: String
    let width: Double
    let height: Double
    let trim: NadeauRect?
    let bleed: NadeauRect?
    let units_explicit: Bool
    let page_count: Int
    let page_index: Int
    let sha256: String
    let warnings: [String]
    let paths: [Path]
}

struct NadeauPlan: Codable, Equatable {
    let name: String
    let palette: [String]
    let layout: String
    let motif: String
    let typography: String
    let imagePrompt: String
    let rationale: String
}

struct NadeauTurn: Codable, Equatable {
    let request: String
    let response: String
}

struct NadeauVariant: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var sku: String
    var title: String
    var titleID: UUID?
    var plan: NadeauPlan
    var history: [NadeauTurn] = []
}

struct NadeauReference: Codable, Equatable, Identifiable {
    var id = UUID()
    let filename: String
    let png: Data
}

struct NadeauJob: Codable, Equatable {
    let sourceName: String
    let source: Data
    let fingerprint: String
    let format: String
    let pageIndex: Int
    let pageCount: Int
    var trim: NadeauRect
    let sourceBleed: NadeauRect?
    let explicitUnits: Bool
    var explicitTrim: Bool
    let warnings: [String]
    let guideLayer: UUID
    let copyLayer: UUID
    var classifications: [UUID: NadeauRole]
    var reviewed = false
    var family = ""
    var brief = ""
    var references: [NadeauReference] = []
    var variants: [NadeauVariant] = []
    var selected: UUID?
    var frontPanel: NadeauRect?
    var copyScopes: [UUID: String]? = nil

    func applyCopyVisibility(to roots: inout [VectorNode], sku: String) {
        VectorProject.editNode(copyLayer, in: &roots) { root in
            for index in root.children.indices {
                let scope = copyScopes?[root.children[index].id]
                root.children[index].visible = scope == nil || scope == sku
            }
        }
    }

    var printRect: CGRect { trim.frame }
    var artworkRect: CGRect { frontPanel?.frame ?? trim.frame }

    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    var allowsProduction: Bool {
        reviewed && classifications.values.contains(.cut) && !classifications.values.contains(.unclassified)
    }

    func isProtected(_ id: UUID, index: HierarchyIndex) -> Bool {
        ([id] + index.ancestors(of: id)).contains { $0 == guideLayer || $0 == copyLayer }
    }

    func validate(in project: VectorProject) throws {
        let roots = project.rootNodes
        let index = project.hierarchyIndex
        let canvas = CGRect(x: 0, y: 0, width: project.width, height: project.height)
        guard !source.isEmpty, source.count <= 40_000_000,
              trim.valid, canvas.insetBy(dx: -0.01, dy: -0.01).contains(printRect),
              sourceBleed.map({ $0.valid && canvas.insetBy(dx: -0.01, dy: -0.01).contains($0.frame) }) ?? true,
              frontPanel.map({ $0.valid && printRect.insetBy(dx: -0.01, dy: -0.01).contains($0.frame) }) ?? true,
              (0..<pageCount).contains(pageIndex), references.count <= 6, variants.count <= 48,
              Set(variants.map(\.id)).count == variants.count,
              selected.map({ id in variants.contains { $0.id == id } }) ?? variants.isEmpty,
              classifications.keys.allSatisfy({ index.ancestors(of: $0).contains(guideLayer) }),
              [guideLayer, copyLayer].allSatisfy({ id in roots.contains { $0.id == id && $0.locked && $0.kind == .layer } }),
              variants.allSatisfy({ variant in roots.contains { $0.id == variant.id && $0.kind == .layer && $0.visible == (variant.id == selected) } })
        else { throw NadeauError.invalidProject }
    }
}

enum NadeauError: LocalizedError {
    case invalidProject, changed, review, source, printScale, noDesign, message(String)

    var errorDescription: String? {
        switch self {
        case .invalidProject: "The packaging project contains invalid metadata or protected layers."
        case .changed: "The packaging project changed while this operation was running. Run it again on the current document."
        case .review: "Review the structural roles, confirm the physical dimensions with your supplier, and select a design before production."
        case .source: "The dieline copy failed its integrity or size check."
        case .printScale: "Keep the reviewed box trim dimensions for this export. Nadeaumatic places the artwork at its original scale."
        case .noDesign: "Select an editable design to continue."
        case .message(let value): value
        }
    }
}

extension VectorProject {
    var nadeauGlueMasks: [VectorShape] {
        guard let job = nadeau else { return [] }
        return shapes.filter { $0.closed && job.classifications[$0.id] == .glue }
    }

    func nadeauSnapshot(for id: UUID?, guides: Bool) -> VectorProject {
        guard let job = nadeau else { return self }
        var copy = self
        copy.nadeau = nil
        copy.updateHierarchy { roots in
            job.applyCopyVisibility(to: &roots, sku: job.variants.first { $0.id == id }?.sku ?? "")
            for i in roots.indices {
                if job.variants.contains(where: { $0.id == roots[i].id }) { roots[i].visible = roots[i].id == id }
                if roots[i].id == job.guideLayer { roots[i].visible = guides }
                if roots[i].id == job.copyLayer, id == nil { roots[i].visible = false }
            }
        }
        return copy
    }
}

extension VectorColor {
    init?(nadeauHex value: String) {
        guard value.count == 7, value.first == "#", let color = UInt32(value.dropFirst(), radix: 16) else { return nil }
        self.init(red: Double((color >> 16) & 255) / 255,
                  green: Double((color >> 8) & 255) / 255, blue: Double(color & 255) / 255)
    }
}
