import AppKit

extension EditorSession {
    func importNadeau(_ result: NadeauIntake, source: Data, name: String) throws {
        guard document.project.nadeau == nil, document.project.shapes.isEmpty else {
            throw NadeauError.message("Open a new Magdobe document to import a different packaging dieline.")
        }
        guard !source.isEmpty, source.count <= 40_000_000, NadeauJob.hash(source) == result.sha256 else {
            throw NadeauError.source
        }
        let canvas = CGRect(x: 0, y: 0, width: result.width, height: result.height)
        let guides = VectorNode(kind: .layer, name: "Protected dieline", locked: true)
        let copy = VectorNode(kind: .layer, name: "Approved copy · locked", locked: true, productionRole: .artwork)
        var geometry: [VectorShape] = []
        var classes: [UUID: NadeauRole] = [:]
        var nodes: [VectorNode] = []
        for contour in result.paths {
            let role = contour.role
            let shape = VectorShape(name: contour.name, kind: .path, anchors: contour.anchors, closed: contour.closed,
                                    fill: role == .glue ? VectorColor(red: 0.12, green: 0.58, blue: 0.34, alpha: 0.13) : nil,
                                    stroke: role.ink, strokeWidth: contour.stroke_width)
            geometry.append(shape)
            classes[shape.id] = role
            var node = VectorNode.object(shape.id)
            node.productionRole = role.production
            nodes.append(node)
        }
        var bounds = CGRect.null
        for shape in geometry where classes[shape.id] == .cut {
            bounds = bounds.union(shape.bounds)
        }
        let inferredTrim = bounds.width > 2 && bounds.height > 2 && canvas.contains(bounds) ? bounds : canvas
        let trim = result.trim ?? NadeauRect(inferredTrim)
        for (label, rect, ink) in [("Trim bounds", trim.frame, NadeauRole.registration.ink),
                                   ("Bleed bounds", result.bleed?.frame, NadeauRole.bleed.ink)] {
            guard let rect = rect else { continue }
            var shape = NadeauArtwork.rectangle(label, rect, nil)
            shape.stroke = ink
            shape.strokeWidth = 0.55
            geometry.append(shape)
            var node = VectorNode.object(shape.id)
            node.productionRole = .legend
            nodes.append(node)
        }
        var job = NadeauJob(sourceName: name, source: source, fingerprint: result.sha256, format: result.format,
                            pageIndex: result.page_index, pageCount: result.page_count, trim: trim,
                            sourceBleed: result.bleed, explicitUnits: result.units_explicit,
                            explicitTrim: result.trim != nil, warnings: result.warnings, guideLayer: guides.id,
                            copyLayer: copy.id, classifications: classes)
        var guideRoot = guides
        guideRoot.children = nodes
        var spec = ProductionSpec()
        spec.name = String(name.prefix(160))
        spec.workflow = .packaging
        spec.trimWidthMM = trim.width / ProductionSpec.pointsPerMM
        spec.trimHeightMM = trim.height / ProductionSpec.pointsPerMM
        spec.safeMM = min(3, min(spec.trimWidthMM, spec.trimHeightMM) / 4)
        let bleed = result.bleed?.frame
        spec.bleedMM = bleed.map { max(0, min(trim.x - $0.minX, trim.y - $0.minY, $0.maxX - trim.frame.maxX, $0.maxY - trim.frame.maxY) / ProductionSpec.pointsPerMM) } ?? 0
        spec.specSource = name
        spec.expectedRoles = [.cut]
        var project = VectorProject(version: 2, width: canvas.width, height: canvas.height, shapes: geometry,
                                    hierarchy: [copy, guideRoot], production: spec, nadeau: job)
        job.frontPanel = NadeauFoldMap.infer(in: project)?.faces.first.map(NadeauRect.init)
        project.nadeau = job
        try setNadeauProject(project, action: "Import Packaging Dieline")
    }

    func setNadeauProject(_ project: VectorProject, action: String) throws {
        _ = try project.validated()
        edit(action) { $0 = project }
        reconcileHierarchyState()
    }

    func classifyNadeau(_ id: UUID, as role: NadeauRole) throws {
        guard var job = document.project.nadeau, job.classifications[id] != nil else { return }
        var project = document.project
        let index = project.hierarchyIndex
        guard let offset = index.shapeIndices[id] else { throw NadeauError.invalidProject }
        let path = project.shapes[offset]
        if role == .glue, path.closed, let copyRoot = index.nodes[job.copyLayer] {
            let copyBounds = copyRoot.objectIDs.compactMap { index.shapeIndices[$0] }.map { project.shapes[$0].bounds }
            guard !copyBounds.contains(where: { $0.intersects(path.bounds) }) else {
                throw NadeauError.message("This glue area overlaps protected approved copy. Keep its existing role until the conflict is resolved.")
            }
        }
        job.classifications[id] = role
        job.reviewed = false
        project.shapes[offset].stroke = role.ink
        project.updateHierarchy { roots in VectorProject.editNode(id, in: &roots) { $0.productionRole = role.production } }
        project.nadeau = job
        project.production?.supplierConfirmed = false
        try setNadeauProject(project, action: "Classify Structural Path")
    }

    func selectNadeau(_ id: UUID) throws {
        var project = document.project
        guard var job = project.nadeau, let target = job.variants.first(where: { $0.id == id }) else { throw NadeauError.noDesign }
        guard job.selected != id else { activeLayerID = id; return }
        job.selected = id
        project.nadeau = job
        project.updateHierarchy { roots in
            job.applyCopyVisibility(to: &roots, sku: target.sku)
            for i in roots.indices where job.variants.contains(where: { $0.id == roots[i].id }) {
                roots[i].visible = roots[i].id == id
            }
        }
        try setNadeauProject(project, action: "Select Packaging Design")
        selection = []; isolatedGroupID = nil; activeLayerID = id
        expandedNodes.insert(id)
    }

    func addNadeauDesigns(_ plans: [NadeauPlan], title: String, family: String, brief: String,
                          initialSKU: String, history: [NadeauTurn] = [], carryImages: [VectorShape] = [],
                          codeIDs: Set<UUID> = []) throws {
        var project = document.project
        guard var job = project.nadeau else { throw NadeauError.invalidProject }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NadeauError.message("Enter the exact product name to print on the design.")
        }
        guard !plans.isEmpty, job.variants.count + plans.count <= 48 else {
            throw NadeauError.message("This project supports up to 48 design and SKU versions.")
        }
        let isFirst = job.selected == nil
        let firstID = UUID()
        job.family = family
        job.brief = brief
        for (offset, plan) in plans.enumerated() {
            let id = offset == 0 ? firstID : UUID()
            let art = try NadeauArtwork.build(plan, title: title, job: job, canvas: CGRect(x: 0, y: 0, width: project.width, height: project.height))
            var artworkNodes = art.shapes.map { VectorNode.object($0.id) }
            let images = carryImages.map { original in
                var copy = original
                copy.id = UUID()
                var node = VectorNode.object(copy.id)
                if codeIDs.contains(original.id) { node.productionRole = .barcode }
                artworkNodes.append(node)
                return copy
            }
            let shapes = art.shapes + images
            job.variants.append(NadeauVariant(id: id, name: plan.name, sku: initialSKU, title: title,
                                              titleID: art.titleID, plan: plan, history: history))
            let layer = VectorNode(id: id, kind: .layer, name: plan.name, visible: false,
                                   children: artworkNodes, productionRole: .artwork)
            project.shapes.append(contentsOf: shapes)
            project.updateHierarchy { roots in
                let insertion = roots.firstIndex { $0.id == job.copyLayer } ?? roots.endIndex
                roots.insert(layer, at: insertion)
            }
        }
        if isFirst {
            job.selected = firstID
            project.updateHierarchy { VectorProject.editNode(firstID, in: &$0) { $0.visible = true } }
        }
        project.nadeau = job
        try setNadeauProject(project, action: plans.count == 1 ? "Add Design Revision" : "Add Packaging Designs")
        try selectNadeau(firstID)
    }

    func duplicateNadeauSKU(sku: String, title: String) throws {
        var project = document.project
        guard var job = project.nadeau, let id = job.selected,
              var variant = job.variants.first(where: { $0.id == id }),
              let original = selectionProject([id]) else { throw NadeauError.noDesign }
        guard job.variants.count < 48, !sku.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !job.variants.contains(where: { $0.sku.caseInsensitiveCompare(sku) == .orderedSame }) else {
            throw NadeauError.message("Enter a new SKU identifier and its exact printed product name.")
        }
        var cloned = remapped(original, offset: .zero, suffix: "")
        let layer = cloned.rootNodes[0]
        let roles = original.hierarchyIndex.productionRoles
        let priorCodes = zip(original.shapes, cloned.shapes).compactMap { prior, copy in
            roles[prior.id] == .barcode ? copy.id : nil
        }
        if let index = original.shapes.firstIndex(where: { $0.id == variant.titleID }) {
            cloned.shapes[index].text = title
            cloned.shapes[index] = NadeauArtwork.fittedTitle(cloned.shapes[index])
            variant.titleID = cloned.shapes[index].id
        } else {
            let artwork = try NadeauArtwork.build(variant.plan, title: title, job: job,
                                                  canvas: CGRect(x: 0, y: 0, width: project.width, height: project.height))
            guard let label = artwork.shapes.first(where: { $0.id == artwork.titleID }) else { throw NadeauError.invalidProject }
            variant.titleID = label.id
            cloned.appendShapes([label], to: layer.id)
        }
        cloned.removeNodes(Set(priorCodes))
        variant.id = layer.id
        variant.sku = sku
        variant.title = title
        job.variants.append(variant)
        project.shapes.append(contentsOf: cloned.shapes)
        project.updateHierarchy { roots in
            guard var root = cloned.rootNodes.first else { return }
            root.visible = false; root.locked = false; root.name = "\(variant.name) · \(sku)"
            let insertion = roots.firstIndex { $0.id == job.copyLayer } ?? roots.endIndex
            roots.insert(root, at: insertion)
        }
        project.nadeau = job
        try setNadeauProject(project, action: "Create Packaging SKU")
        try selectNadeau(layer.id)
    }

    func placeNadeauImage(_ data: Data, name: String, barcode: Bool = false) throws {
        var project = document.project
        guard let job = project.nadeau, let id = job.selected else { throw NadeauError.noDesign }
        guard !project.hierarchyIndex.locked.contains(id) else {
            throw NadeauError.message("Unlock the active design in the editor before placing an image.")
        }
        let shape = try NadeauArtwork.image(data, name: name, in: job.artworkRect)
        project.appendShapes([shape], to: id)
        if barcode {
            project.updateHierarchy { VectorProject.editNode(shape.id, in: &$0) { $0.productionRole = .barcode } }
        }
        try setNadeauProject(project, action: barcode ? "Place Packaging Code" : "Place Product Image")
        selection = [shape.id]; activeLayerID = id
    }

    func lockNadeauCopy(_ value: String, rect: CGRect, pointSize: Double, sku: String? = nil) throws {
        var project = document.project
        guard var job = project.nadeau else { throw NadeauError.invalidProject }
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, value.count <= 10_000,
              pointSize.isFinite, pointSize >= 2, pointSize <= 200, NadeauRect(rect).valid,
              rect.width > 4, rect.height > 4, job.printRect.contains(rect),
              sku.map({ candidate in job.variants.contains { $0.sku == candidate && !candidate.isEmpty } }) ?? true
        else {
            throw NadeauError.message("Enter exact approved text, a valid point size, and a text box inside trim.")
        }
        guard !project.nadeauGlueMasks.contains(where: { $0.bounds.intersects(rect) }) else {
            throw NadeauError.message("Approved copy must be placed clear of protected glue areas.")
        }
        let index = project.hierarchyIndex
        let protectedBlocks = index.nodes[job.copyLayer]?.children ?? []
        for block in protectedBlocks {
            let existingSKU = job.copyScopes?[block.id]
            guard existingSKU == nil || sku == nil || sku == existingSKU else { continue }
            if block.objectIDs.compactMap({ index.shapeIndices[$0] }).contains(where: { project.shapes[$0].bounds.intersects(rect) }) {
                throw NadeauError.message("The new block overlaps protected copy for this version. Choose another location.")
            }
        }
        let background = NadeauArtwork.rectangle("Approved copy backing", rect, .paper)
        let shape = NadeauArtwork.text("Approved regulatory copy", value, rect: rect.insetBy(dx: 2, dy: 2),
                                       color: .ink, size: pointSize)
        let layout = SVGTextLayout(shape)
        let outlined = try layout.outline().boundingBoxOfPath
        guard !layout.lines.isEmpty, !outlined.isNull, shape.bounds.insetBy(dx: -0.1, dy: -0.1).contains(outlined) else {
            throw NadeauError.message("The approved text may be clipped. Enlarge the box or adjust the font size before locking it.")
        }
        let name = sku.map { "Approved copy · \($0)" } ?? "Approved copy · entire family"
        let block = VectorNode(kind: .group, name: name, children: [.object(background.id), .object(shape.id)])
        if let sku { job.copyScopes = (job.copyScopes ?? [:]).merging([block.id: sku]) { current, _ in current } }
        let active = job.variants.first { $0.id == job.selected }?.sku ?? ""
        project.nadeau = job
        project.shapes += [background, shape]
        project.updateHierarchy { roots in
            VectorProject.editChildren(in: &roots, of: job.copyLayer) { $0.append(block) }
            job.applyCopyVisibility(to: &roots, sku: active)
        }
        try setNadeauProject(project, action: "Lock Approved Packaging Copy")
    }

    func setDielineTrimToCutBounds() throws {
        var project = document.project
        guard var job = project.nadeau, job.variants.isEmpty,
              project.hierarchyIndex.nodes[job.copyLayer]?.children.isEmpty == true,
              var spec = project.production else { throw NadeauError.review }
        let bounds = project.shapes.filter { job.classifications[$0.id] == .cut }.reduce(CGRect.null) { $0.union($1.bounds) }
        let canvas = CGRect(x: 0, y: 0, width: project.width, height: project.height)
        guard bounds.width > 2, bounds.height > 2, canvas.contains(bounds) else {
            throw NadeauError.message("Classify the complete in-bounds cut outline first.")
        }
        job.trim = NadeauRect(bounds)
        job.explicitTrim = false
        job.reviewed = false
        if let front = job.frontPanel, !bounds.contains(front.frame) { job.frontPanel = nil }
        spec.trimWidthMM = bounds.width / ProductionSpec.pointsPerMM
        spec.trimHeightMM = bounds.height / ProductionSpec.pointsPerMM
        spec.safeMM = min(spec.safeMM, min(spec.trimWidthMM, spec.trimHeightMM) / 4)
        spec.bleedMM = 0
        spec.supplierConfirmed = false
        if let guideIndex = project.shapes.firstIndex(where: { job.classifications[$0.id] == nil && $0.name == "Trim bounds" }) {
            project.shapes[guideIndex].resize(to: bounds)
        }
        project.nadeau = job
        project.production = spec
        try setNadeauProject(project, action: "Use Cut Bounds as Trim")
    }
}

enum NadeauArtworkPlacement: String, CaseIterable, Identifiable {
    case frontFace, fullBlank
    var id: Self { self }
    var title: String {
        switch self {
        case .frontFace: "Fit to Design Face"
        case .fullBlank: "Align to Full Dieline"
        }
    }
}

extension EditorSession {
    func startNadeauDrawing() throws {
        var project = document.project
        let id = try addEmptyNadeauDesign("My design", to: &project)
        try setNadeauProject(project, action: "Start Box Drawing")
        activeLayerID = id
        expandedNodes.insert(id)
    }

    private func addEmptyNadeauDesign(_ name: String, to project: inout VectorProject) throws -> UUID {
        guard var job = project.nadeau, job.variants.isEmpty else { throw NadeauError.invalidProject }
        let plan = NadeauPlan(name: name, palette: ["#FFFFFF", "#111111", "#4765A3"], layout: "centered",
                              motif: "none", typography: "sans", imagePrompt: "", rationale: "")
        let layer = VectorNode(kind: .layer, name: name, productionRole: .artwork)
        job.variants.append(NadeauVariant(id: layer.id, name: name, sku: "", title: "", plan: plan))
        job.selected = layer.id
        project.nadeau = job
        project.updateHierarchy { roots in
            let insertion = roots.firstIndex { $0.id == job.copyLayer } ?? roots.endIndex
            roots.insert(layer, at: insertion)
        }
        return layer.id
    }

    func placeNadeauArtwork(_ source: VectorProject, name: String, placement: NadeauArtworkPlacement = .frontFace,
                            startDesign: Bool = false) throws {
        var target = document.project
        guard let job = target.nadeau else { throw NadeauError.noDesign }
        let active: UUID
        if let selected = job.selected { active = selected }
        else if startDesign { active = try addEmptyNadeauDesign(name, to: &target) }
        else { throw NadeauError.noDesign }
        guard !target.hierarchyIndex.locked.contains(active) else {
            throw NadeauError.message("Unlock the active design before importing Magdobe artwork.")
        }
        guard source.nadeau == nil else {
            throw NadeauError.message("Select a standalone Magdobe artwork project to import into the dieline.")
        }
        _ = try source.validated()
        let index = source.hierarchyIndex
        var visible = source
        visible.removeNodes(Set(source.shapes.compactMap { shape in
            if index.hidden.contains(shape.id) { return shape.id }
            if let role = index.productionRoles[shape.id], role != .artwork && role != .barcode { return shape.id }
            return nil
        }))
        guard !visible.shapes.isEmpty else { throw NadeauError.message("The Magdobe artwork project has no visible print objects.") }
        let sourceFrame = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let destination: CGRect
        let bounds: CGRect
        switch placement {
        case .frontFace:
            let box = job.artworkRect
            let padding = min(box.width, box.height) * 0.07
            destination = box.insetBy(dx: padding, dy: padding)
            bounds = visible.shapes.reduce(CGRect.null) { bounds, shape in
                let stroke = shape.stroke != nil && shape.kind != .text ? shape.strokeWidth / 2 : 0
                return bounds.union(shape.bounds.insetBy(dx: -stroke, dy: -stroke))
            }
        case .fullBlank:
            destination = CGRect(x: 0, y: 0, width: target.width, height: target.height)
            bounds = sourceFrame
        }
        let scale = min(destination.width / max(1, bounds.width), destination.height / max(1, bounds.height))
        let offset = CGSize(width: destination.midX - bounds.midX * scale, height: destination.midY - bounds.midY * scale)
        func point(_ value: VectorPoint) -> VectorPoint {
            VectorPoint(value.x * scale + offset.width, value.y * scale + offset.height)
        }
        var imported = remapped(visible, offset: .zero, suffix: "")
        for i in imported.shapes.indices {
            var shape = imported.shapes[i]
            shape.x = shape.x * scale + offset.width; shape.y = shape.y * scale + offset.height
            shape.width *= scale; shape.height *= scale
            shape.strokeWidth *= scale
            shape.fontSize *= scale
            shape.contours = shape.contours.map { contour in
                contour.map { original in
                    var anchor = original
                    anchor.point = point(anchor.point)
                    anchor.incoming = anchor.incoming.map(point)
                    anchor.outgoing = anchor.outgoing.map(point)
                    return anchor
                }
            }
            imported.shapes[i] = shape
        }
        // Roles inherited from removed source metadata are restricted to print art and code objects.
        func artworkNodes(_ nodes: [VectorNode]) -> [VectorNode] {
            nodes.map { original in
                var node = original
                if node.productionRole != .barcode { node.productionRole = nil }
                node.children = artworkNodes(node.children)
                return node
            }
        }
        let layer = VectorNode(kind: .layer, name: name, children: artworkNodes(imported.rootNodes), productionRole: .artwork)
        target.shapes += imported.shapes
        target.updateHierarchy { roots in VectorProject.editChildren(in: &roots, of: active) { $0.append(layer) } }
        try setNadeauProject(target, action: "Import Magdobe Artwork")
        selection = [layer.id]; activeLayerID = active
        expandedNodes.formUnion([active, layer.id])
    }
}
