import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct NadeauView: View {
    enum Tab: String, CaseIterable { case dieline = "Dieline", designs = "Designs", fold = "Fold", production = "Production" }

    @ObservedObject var session: EditorSession
    @ObservedObject var document: VectorDocument
    @ObservedObject private var providers = ProviderSettings.shared
    @StateObject private var worker = NadeauWorker()
    @Environment(\.dismiss) private var dismiss
    @State private var tab = Tab.dieline
    @State private var page = 1
    @State private var selectedPath: UUID?
    @State private var family = ""
    @State private var sku = ""
    @State private var title = ""
    @State private var brief = ""
    @State private var revision = ""
    @State private var textProvider = ProductionAIProvider.codex
    @State private var textModel = ""
    @State private var comparison: [UUID] = []
    @State private var showFullBlank = false
    @State private var pendingImage: Data?
    @State private var pendingImageVariant: UUID?
    @State private var copyText = ""
    @State private var copyX = 0.0
    @State private var copyY = 0.0
    @State private var copyWidth = 50.0
    @State private var copyHeight = 30.0
    @State private var copyPointSize = 8.0
    @State private var showingCopy = false
    @State private var copyForFamily = false
    @State private var showingSKU = false
    @State private var skuName = ""
    @State private var skuTitle = ""
    @State private var expectedCodes = ""
    @State private var check: NadeauCheckResult?
    @State private var pressCheck: ProductionCheckResult?

    init(session: EditorSession) {
        self.session = session
        document = session.document
    }

    private var project: VectorProject { document.project }
    private var job: NadeauJob? { project.nadeau }
    private var selected: NadeauVariant? { job?.variants.first { $0.id == job?.selected } }
    private var ready: Bool { job?.allowsProduction == true && selected != nil }
    private let pt = ProductionSpec.pointsPerMM

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "shippingbox").font(.system(size: 23, weight: .medium)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text("NADEAU").font(.title2.weight(.bold)).tracking(2)
                    Text(job.flatMap { $0.family.isEmpty ? nil : $0.family } ?? "Packaging Studio").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Workspace", selection: $tab) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(width: 342).disabled(job == nil || worker.busy)
            }.padding(.horizontal, 22).padding(.vertical, 15)
            Divider()
            Group {
                if let job {
                    switch tab {
                    case .dieline: dieline(job)
                    case .designs: designs(job)
                    case .fold: NadeauFoldView(project: project)
                    case .production: production(job)
                    }
                } else { importView }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).disabled(worker.busy)
            Divider()
            HStack(spacing: 10) {
                if worker.busy { ProgressView().controlSize(.small) }
                Text(worker.error ?? worker.status)
                    .foregroundStyle(worker.error == nil ? Color.secondary : Color.red)
                    .textSelection(.enabled)
                Spacer()
                if worker.busy { Button("Cancel Operation", action: worker.cancel) }
                else { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
            }.padding(14)
        }
        .frame(width: 1030, height: 720)
        .background(PaperTexture.surface).tint(PaperTexture.accent)
        .interactiveDismissDisabled(worker.busy)
        .onAppear(perform: loadJob)
        .onChange(of: document.revision) { _, _ in check = nil; pressCheck = nil }
        .sheet(isPresented: $showingCopy, content: approvedCopy)
        .sheet(isPresented: $showingSKU, content: skuEditor)
    }

    private var importView: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label("Import a dieline", systemImage: "doc.badge.plus").font(.title.bold())
            Text("Choose an SVG, PDF, or Illustrator file saved with a PDF rendition. The original is embedded in the editable project and imported paths are locked.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Stepper("PDF / AI page \(page)", value: $page, in: 1...500)
                Button("Choose Dieline…", action: importDieline).buttonStyle(.borderedProminent)
                    .disabled(!project.shapes.isEmpty)
            }
            if !project.shapes.isEmpty {
                Text("Open a new Magdobe document to start a packaging project.").foregroundStyle(.secondary)
            }
        }.frame(width: 470).padding(30)
    }

    private func dieline(_ job: NadeauJob) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(job.sourceName).font(.headline).lineLimit(1)
                    Spacer()
                    Button("Save Original…") { saveOriginal(job) }
                }
                NadeauFlatPreview(project: project, highlight: selectedPath)
                    .frame(maxHeight: .infinity)
                Text("Page \(job.pageIndex + 1) of \(job.pageCount)  ·  \(job.explicitUnits ? "Physical units" : "SVG pixel scale")")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Structural review").font(.headline)
                    Text("\((job.trim.width / pt).formatted(.number.precision(.fractionLength(2)))) × \((job.trim.height / pt).formatted(.number.precision(.fractionLength(2)))) mm trim")
                        .font(.title3.monospacedDigit())
                    Text(job.explicitTrim ? "Trim box from the source." : "Trim inferred from a named cut outline or the artboard. Confirm against the supplier's dimensions.")
                        .font(.caption).foregroundStyle(.secondary)
                    if !job.explicitTrim, job.variants.isEmpty, job.classifications.values.contains(.cut) {
                        Button("Use Cut Bounds as Trim") { apply { try session.setDielineTrimToCutBounds() } }
                    }
                    if let spec = project.production {
                        Text("Bleed setting \(spec.bleedMM.formatted(.number.precision(.fractionLength(2)))) mm")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading) {
                        ForEach(NadeauRole.allCases) { role in
                            let count = job.classifications.values.filter { $0 == role }.count
                            if count > 0 {
                                Label("\(role.label) \(count)", systemImage: "circle.fill")
                                    .font(.caption).foregroundStyle(role.ink.color)
                            }
                        }
                    }
                    let paths = project.shapes.filter { job.classifications[$0.id] != nil }
                    if !paths.isEmpty {
                        Picker("Path", selection: $selectedPath) {
                            Text("Select a path…").tag(UUID?.none)
                            ForEach(paths) { path in
                                Text(path.name).lineLimit(1).tag(Optional(path.id))
                            }
                        }.onChange(of: selectedPath) { _, next in
                            if next == nil { session.selection = [] }
                        }
                        if let id = selectedPath, let role = job.classifications[id] {
                            Picker("Role", selection: Binding(get: { role }, set: { value in
                                apply { try session.classifyNadeau(id, as: value) }
                            })) {
                                ForEach(NadeauRole.allCases) { Text($0.label).tag($0) }
                            }
                        }
                    }
                    if !job.warnings.isEmpty {
                        DisclosureGroup("Import notes") {
                            ForEach(Array(job.warnings.enumerated()), id: \.offset) { entry in
                                Text(entry.element).font(.caption).foregroundStyle(.secondary).padding(.top, 4)
                            }
                        }
                    }
                    if let map = NadeauFoldMap.infer(in: project), job.variants.isEmpty {
                        Picker("Design face", selection: Binding(get: {
                            map.faces.firstIndex { $0 == job.frontPanel?.frame } ?? -1
                        }, set: { chosen in
                            apply {
                                var draft = project
                                draft.nadeau?.frontPanel = map.faces.indices.contains(chosen) ? NadeauRect(map.faces[chosen]) : nil
                                try session.setNadeauProject(draft, action: "Choose Design Face")
                            }
                        })) {
                            Text("Entire trim").tag(-1)
                            ForEach(Array(map.faces.enumerated()), id: \.offset) { Text("Face \($0.offset + 1)").tag($0.offset) }
                        }
                    }
                    Divider()
                    Toggle("I checked roles, trim and scale against the source dieline",
                           isOn: Binding(get: { job.reviewed }, set: confirmStructure))
                        .disabled(job.classifications.values.contains(.unclassified) || !job.classifications.values.contains(.cut))
                    Text("Assign every unresolved path a role. Mark annotations as Reference. Confirm the physical stock and tooling separately with your supplier.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(18)
            }.frame(width: 352)
        }
    }

    private func designs(_ job: NadeauJob) -> some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if job.variants.isEmpty {
                        Text("Design brief").font(.title2.bold())
                        Text("Add the product name exactly as it should print. Briefs and references guide the look. Add approved packaging copy separately.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Text("Compare designs").font(.title2.bold())
                            Spacer()
                            if job.frontPanel != nil { Toggle("Full dieline", isOn: $showFullBlank) }
                            Button("Comparison PDF…", action: exportComparison).disabled(comparison.count < 2)
                        }
                        let cards = job.variants.filter { comparison.contains($0.id) }
                        if cards.isEmpty { Text("Choose designs from the list to compare.").foregroundStyle(.secondary) }
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                            ForEach(cards) { variant in designCard(variant) }
                        }
                        if let selected {
                            Text("Revision conversation").font(.headline).padding(.top, 8)
                            ForEach(Array(selected.history.enumerated()), id: \.offset) { item in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.element.request).font(.callout.weight(.medium))
                                    Text(item.element.response).font(.callout).foregroundStyle(.secondary)
                                }.padding(.vertical, 3)
                            }
                            TextField("Describe a visual change…", text: $revision, axis: .vertical).lineLimit(2...4)
                            Button("Create Revision", action: revise).disabled(revision.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                    if let pendingImage, let image = NSImage(data: pendingImage) {
                        Divider()
                        Text("Review generated imagery").font(.headline)
                        Image(nsImage: image).resizable().scaledToFit().frame(maxHeight: 160)
                        Label("Check product likeness and markings before placing the image.", systemImage: "eye")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Place in Selected Design") { placeGenerated(pendingImage) }
                                .disabled(selected?.id != pendingImageVariant)
                            Button("Discard") { clearImage() }
                        }
                    }
                }.padding(18)
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    TextField("Product family", text: $family)
                    TextField("Exact product name", text: $title)
                    TextField("Initial SKU (optional)", text: $sku)
                    TextField("Creative brief", text: $brief, axis: .vertical).lineLimit(3...7)
                    HStack {
                        Text("References").font(.headline)
                        Spacer()
                        Button("Add Image…", action: addReference).disabled(job.references.count >= 6)
                    }
                    ForEach(job.references) { item in
                        HStack {
                            Label(item.filename, systemImage: "photo").lineLimit(1)
                            Spacer()
                            Button { removeReference(item.id) } label: { Image(systemName: "minus.circle") }
                                .buttonStyle(.plain).help("Remove reference")
                        }.font(.caption)
                    }
                    Picker("Text provider", selection: $textProvider) {
                        ForEach(ProductionAIProvider.allCases) { Text($0.title).tag($0) }
                    }
                    if textProvider.requiresModel { TextField("Text model", text: $textModel) }
                    Button("Generate Four Designs", action: generate).buttonStyle(.borderedProminent)
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                  || brief.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if !job.variants.isEmpty { variantActions(job) }
                }.padding(18).textFieldStyle(.roundedBorder)
            }.frame(width: 326)
        }
    }

    private func designCard(_ variant: NadeauVariant) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            NadeauFlatPreview(project: project.nadeauSnapshot(for: variant.id, guides: false),
                              area: showFullBlank ? job?.printRect : job?.artworkRect).frame(height: 146)
            HStack {
                VStack(alignment: .leading) {
                    Text(variant.name).font(.headline).lineLimit(1)
                    if !variant.sku.isEmpty { Text(variant.sku).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Button(selected?.id == variant.id ? "Selected" : "Select") {
                    apply { try session.selectNadeau(variant.id) }
                }.disabled(selected?.id == variant.id)
            }
            Text(variant.plan.rationale).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }.padding(10).background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
    }

    private func variantActions(_ job: NadeauJob) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Designs and SKUs").font(.headline)
            ForEach(job.variants) { item in
                HStack {
                    Toggle(isOn: Binding(get: { comparison.contains(item.id) }, set: { toggleComparison(item.id, $0) })) {
                        Text(item.sku.isEmpty ? item.name : "\(item.name) · \(item.sku)").lineLimit(1)
                    }.help("Include this version in the comparison")
                    Spacer()
                    if selected?.id == item.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).accessibilityLabel("Active design") }
                    else { Button("Select") { apply { try session.selectNadeau(item.id) } }.buttonStyle(.plain).foregroundStyle(.tint) }
                }
            }
            if selected != nil {
                Button("Edit Selected on Canvas") {
                    if let id = selected?.id { apply { try session.selectNadeau(id) }; session.fit(); dismiss() }
                }
                Button("Duplicate as New SKU…") { skuName = ""; skuTitle = ""; showingSKU = true }
                Menu("Import Magdobe Artwork") {
                    ForEach(NadeauArtworkPlacement.allCases) { placement in
                        Button("\(placement.title)…") { importMagdobeArtwork(placement) }
                    }
                }
                Menu("Product Imagery") {
                    Button("Generate with \(providers.imageProvider.title)", action: generateImage)
                    Button("Place Image…") { placeFile(barcode: false) }
                    Button("Place Barcode or QR Image…") { placeFile(barcode: true) }
                }
            }
            Button("Add and Lock Approved Copy…", action: openCopyEditor)
        }
    }

    private func production(_ job: NadeauJob) -> some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    Text("Review and export").font(.title2.bold())
                    if let selected { Text([selected.name, selected.sku].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary) }
                    if !ready {
                        Label("Select a design and confirm the structural review before creating production files.", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.secondary)
                    }
                    Button("Save Editable Project…") { dismiss(); session.saveProject(saveAs: true) }
                    Button("Check with PressCheck", action: runPressCheck).disabled(!ready)
                    Button("Export Full-Scale RGB Proof PDF…", action: exportProof).disabled(!ready)
                    Button("Printer Profile and Production PDF/X…") { openProductionSetup() }.disabled(!ready)
                    if hasPlacedImages {
                        Button("Export Checked CMYK PDF with Images…", action: exportMixedCMYK).disabled(!ready)
                    }
                    Button("Check a PDF’s Dimensions and Color…", action: checkPDF).disabled(project.production == nil)
                    Text("PressCheck screens the physical-size SVG. Printer-profile export uses Ghostscript. PDF/X-4 applies to vector-only artwork.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Production PDFs leave classified closed glue areas unprinted. Use the original dieline for tooling.")
                        .font(.caption).foregroundStyle(.secondary)
                    Divider()
                    Text("Barcode and QR decoding").font(.headline)
                    TextField("Expected values, one per line", text: $expectedCodes, axis: .vertical).lineLimit(2...4)
                        .textFieldStyle(.roundedBorder)
                    Button("Decode Selected Design", action: decodeDesign).disabled(!ready)
                    Button("Decode Image or PDF…", action: decodeFile)
                    Text("Decoding reads payloads and compares expected values. Formal print-quality grading requires a calibrated verifier.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(22)
            }.frame(width: 418)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let pressCheck {
                        ProductionReportSummary(result: pressCheck) {
                            if let report = pressCheck.reportURL { NSWorkspace.shared.open(report) }
                        }
                    } else if let check {
                        Text("Check results").font(.headline)
                        ForEach(check.pages ?? [], id: \.page) { item in
                            Text("Page \(item.page) · \(item.trim_width_mm.formatted()) × \(item.trim_height_mm.formatted()) mm")
                                .font(.callout.weight(.semibold))
                            Text(item.color_spaces.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(Array((check.codes ?? []).enumerated()), id: \.offset) { item in
                            let code = item.element
                            VStack(alignment: .leading, spacing: 3) {
                                Label("\(code.format) · page \(code.page)", systemImage: "barcode.viewfinder").font(.caption)
                                Text(code.text).textSelection(.enabled)
                                if let match = code.matches_expected {
                                    Text(match ? "Expected payload matched" : "Unexpected payload")
                                        .font(.caption).foregroundStyle(match ? Color.green : Color.red)
                                }
                            }
                        }
                        ForEach(Array(check.findings.enumerated()), id: \.offset) { item in
                            let finding = item.element
                            Label(finding.message, systemImage: finding.severity == "info" ? "info.circle" : "exclamationmark.triangle")
                                .foregroundStyle(finding.severity == "error" ? Color.red : Color.secondary).font(.callout)
                        }
                    } else {
                        NadeauFlatPreview(project: project, area: job.printRect).frame(height: 335)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
            }
        }
    }

    private func approvedCopy() -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Lock approved copy").font(.title2.bold())
            Text("Enter approved wording and confirm its position on the flat proof.")
                .foregroundStyle(.secondary)
            if let sku = selected?.sku, !sku.isEmpty {
                Toggle("Apply the exact block to the entire family", isOn: $copyForFamily)
                if !copyForFamily { Text("Applies only to SKU \(sku).").font(.caption).foregroundStyle(.secondary) }
            } else {
                Text("Applies to the entire family. Select a named SKU to lock SKU-specific copy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextEditor(text: $copyText).font(.body).frame(minHeight: 100)
                .border(Color.secondary.opacity(0.2))
            Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 11) {
                GridRow { TextField("X (mm)", value: $copyX, format: .number); TextField("Y (mm)", value: $copyY, format: .number) }
                GridRow { TextField("Width (mm)", value: $copyWidth, format: .number); TextField("Height (mm)", value: $copyHeight, format: .number) }
                GridRow { TextField("Point size", value: $copyPointSize, format: .number) }
            }.textFieldStyle(.roundedBorder)
            Text("X and Y measure from the top-left of the imported artboard.").font(.caption).foregroundStyle(.secondary)
            if let error = worker.error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { showingCopy = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Lock Copy") {
                    apply {
                        try session.lockNadeauCopy(copyText, rect: CGRect(x: copyX * pt, y: copyY * pt,
                                                                        width: copyWidth * pt, height: copyHeight * pt), pointSize: copyPointSize,
                                                   sku: copyForFamily || selected?.sku.isEmpty != false ? nil : selected?.sku)
                        showingCopy = false
                    }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width: 470)
    }

    private func skuEditor() -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Duplicate as new SKU").font(.title2.bold())
            TextField("SKU identifier", text: $skuName)
            TextField("Exact product name", text: $skuTitle)
            Text("Place and decode the new SKU’s barcode separately.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = worker.error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Button("Cancel") { showingSKU = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Create SKU") {
                    apply {
                        try session.duplicateNadeauSKU(sku: skuName, title: skuTitle)
                        if let id = session.document.project.nadeau?.selected { toggleComparison(id, true) }
                        showingSKU = false
                    }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width: 410).textFieldStyle(.roundedBorder)
    }

    private func toggleComparison(_ id: UUID, _ include: Bool) {
        comparison.removeAll { $0 == id }
        if include {
            if comparison.count == 4 { comparison.removeFirst() }
            comparison.append(id)
        }
    }

    private func apply(_ operation: () throws -> Void) {
        worker.error = nil
        do { try operation() } catch { worker.error = error.localizedDescription }
    }
}

struct NadeauFlatPreview: View {
    var project: VectorProject
    var area: CGRect? = nil
    var highlight: UUID? = nil

    var body: some View {
        Canvas { graphics, size in
            let source = area ?? CGRect(x: 0, y: 0, width: project.width, height: project.height)
            let scale = min((size.width - 12) / source.width, (size.height - 12) / source.height)
            guard scale > 0 else { return }
            let target = CGRect(x: (size.width - source.width * scale) / 2, y: (size.height - source.height * scale) / 2,
                                width: source.width * scale, height: source.height * scale)
            graphics.withCGContext { context in
                context.setFillColor(NSColor.white.cgColor)
                context.fill(target)
                context.saveGState()
                context.clip(to: target)
                context.translateBy(x: target.minX, y: target.minY)
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: -source.minX, y: -source.minY)
                VectorRenderer.draw(project, in: context)
                if let highlight, let path = project.shapes.first(where: { $0.id == highlight }) {
                    context.setStrokeColor(NSColor.systemOrange.cgColor)
                    context.setLineWidth(2.5 / scale)
                    context.addPath(path.cgPath)
                    context.strokePath()
                }
                context.restoreGState()
            }
        }.background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityLabel("Flat packaging artwork")
    }
}

private extension NadeauView {
    func loadJob() {
        guard let job else { return }
        family = job.family
        brief = job.brief
        title = selected?.title ?? ""
        sku = selected?.sku ?? ""
        comparison = Array(job.variants.suffix(4).map(\.id))
    }

    func importDieline() {
        let index = page - 1
        let whenStarted = document.revision
        worker.perform("Inspecting dieline…") { folder in
            let url = try await NadeauWorker.openFile(extensions: ["ai", "pdf", "svg"])
            let source = try NadeauWorker.readFile(url)
            let input = folder.appendingPathComponent("dieline").appendingPathExtension(url.pathExtension.lowercased())
            try source.write(to: input)
            try await worker.run("intake", folder: folder, request: ["path": input.path, "page_index": url.pathExtension.lowercased() == "svg" ? 0 : index])
            let result = try worker.read(NadeauIntake.self, in: folder)
            guard document.revision == whenStarted else { throw NadeauError.changed }
            try session.importNadeau(result, source: source, name: url.lastPathComponent)
            session.fit()
            worker.status = "Original embedded. Review the detected paths."
        }
    }

    func saveOriginal(_ job: NadeauJob) {
        worker.perform("Saving original…") { _ in
            guard NadeauJob.hash(job.source) == job.fingerprint else { throw NadeauError.source }
            let fileType = UTType(filenameExtension: URL(fileURLWithPath: job.sourceName).pathExtension) ?? .data
            let url = try await NadeauWorker.save(job.source, name: job.sourceName, type: fileType)
            worker.status = "Saved \(url.lastPathComponent)"
        }
    }

    func confirmStructure(_ confirmed: Bool) {
        apply {
            var snapshot = project
            guard var job = snapshot.nadeau else { throw NadeauError.invalidProject }
            job.reviewed = confirmed
            snapshot.nadeau = job
            // This records the user's review of the structure. Print tolerances are confirmed in Production Setup.
            if !confirmed { snapshot.production?.supplierConfirmed = false }
            try session.setNadeauProject(snapshot, action: confirmed ? "Confirm Dieline Review" : "Reopen Dieline Review")
        }
    }

    func addReference() {
        worker.perform("Adding reference image…") { _ in
            let url = try await NadeauWorker.openFile(types: [.image])
            let image = try VectorImageAsset.normalizedPNG(NadeauWorker.readFile(url), maxDimension: 1400)
            var current = document.project
            guard current.nadeau?.references.count ?? 6 < 6 else { throw NadeauError.invalidProject }
            current.nadeau?.references.append(NadeauReference(filename: url.lastPathComponent, png: image))
            try session.setNadeauProject(current, action: "Add Packaging Reference")
        }
    }

    func removeReference(_ id: UUID) {
        apply {
            var current = project
            current.nadeau?.references.removeAll { $0.id == id }
            try session.setNadeauProject(current, action: "Remove Packaging Reference")
        }
    }

    func connection() throws -> ProviderConnection {
        let provider = textProvider
        let base = try ProviderConnection.connection(id: provider.rawValue, settings: providers)
        let model = textModel.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !provider.requiresModel || (!model.isEmpty && model.utf8.count <= 256 && model.rangeOfCharacter(from: .controlCharacters) == nil) else {
            throw NadeauError.message("Enter the selected provider's text model.")
        }
        return ProviderConnection(id: base.id, model: provider.requiresModel ? model : base.model,
                                  baseURL: base.baseURL, apiKey: base.apiKey)
    }

    func generate() {
        planDesigns(revising: nil)
    }

    func revise() {
        guard let selected else { return }
        planDesigns(revising: selected)
    }

    func planDesigns(revising variant: NadeauVariant?) {
        guard let job else { return }
        let stamp = document.revision
        let exactCopy = variant.flatMap { variant in project.shapes.first(where: { $0.id == variant.titleID })?.text }
            ?? variant?.title ?? title
        let sourceBrief = variant != nil ? job.brief : brief
        let newFamily = variant != nil ? job.family : family
        let newSKU = variant?.sku ?? sku
        let instruction = revision
        let source = project
        worker.perform(variant == nil ? "Developing four design directions…" : "Developing a new visual revision…") { folder in
            guard job.variants.count + (variant == nil ? 4 : 1) <= 48,
                  sourceBrief.count <= 16_000, exactCopy.count <= 160, newFamily.count <= 120,
                  newSKU.count <= 100, instruction.count <= 3_000 else {
                throw NadeauError.message("Shorten the inputs or start a new project if this one has 48 versions.")
            }
            var request: [String: Any] = ["brief": sourceBrief, "references": try NadeauWorker.stageReferences(job.references, in: folder)]
            if let variant {
                request["current"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(variant.plan))
                request["revision"] = instruction
                request["history"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Array(variant.history.suffix(6))))
            }
            try await worker.run("design", folder: folder, request: request, connection: connection())
            let outcome = try worker.read(NadeauPlanResult.self, in: folder, file: "nadeau-design.json")
            guard outcome.designs.count == (variant == nil ? 4 : 1) else { throw NadeauError.invalidProject }
            guard stamp == document.revision else { throw NadeauError.changed }
            var images: [VectorShape] = []
            if let variant {
                let index = source.hierarchyIndex
                images = source.shapes.filter {
                    $0.kind == .image && index.ancestors(of: $0.id).contains(variant.id) &&
                        !index.hidden.contains($0.id)
                }
            }
            let turns = variant.map { $0.history + [NadeauTurn(request: instruction, response: outcome.response)] } ?? []
            try session.addNadeauDesigns(outcome.designs, title: exactCopy, family: newFamily, brief: sourceBrief,
                                         initialSKU: newSKU, history: turns, carryImages: images,
                                         codeIDs: Set(images.filter { source.hierarchyIndex.productionRoles[$0.id] == .barcode }.map(\.id)))
            if variant == nil {
                comparison = Array((session.document.project.nadeau?.variants ?? []).suffix(4).map(\.id))
            } else if let new = session.document.project.nadeau?.selected {
                toggleComparison(new, true)
                revision = ""
            }
            worker.status = variant == nil ? "Four editable designs are ready." : "Revision saved as a new version."
        }
    }

    func generateImage() {
        guard let selected, let job else { return }
        worker.perform("Generating product imagery…") { folder in
            let direction = try JSONSerialization.jsonObject(with: JSONEncoder().encode(selected.plan))
            let request: [String: Any] = ["design": direction, "references": try NadeauWorker.stageReferences(job.references, in: folder)]
            try await worker.run("image", folder: folder, request: request, connection: ProviderConnection.image(providers))
            let data = try Data(contentsOf: folder.appendingPathComponent("product-image.png"))
            guard VectorImageAsset.isPNG(data) else { throw NadeauError.message("The image provider returned an unreadable PNG.") }
            pendingImageVariant = selected.id
            pendingImage = data
        }
    }

    func clearImage() { pendingImage = nil; pendingImageVariant = nil }

    func placeGenerated(_ data: Data) {
        apply {
            try session.placeNadeauImage(data, name: "Generated product image")
            clearImage()
        }
    }

    func placeFile(barcode: Bool) {
        worker.perform(barcode ? "Placing code image…" : "Placing product image…") { _ in
            let url = try await NadeauWorker.openFile(types: [.image])
            let image = try VectorImageAsset.normalizedPNG(NadeauWorker.readFile(url))
            try session.placeNadeauImage(image, name: url.deletingPathExtension().lastPathComponent, barcode: barcode)
        }
    }

    func importMagdobeArtwork(_ placement: NadeauArtworkPlacement) {
        worker.perform("Importing editable Magdobe artwork…") { _ in
            let file = try await NadeauWorker.openFile(types: [.magnusVector], extensions: ["mvector"])
            let source = try JSONDecoder().decode(VectorProject.self, from: NadeauWorker.readFile(file, size: 160_000_000))
            try session.placeNadeauArtwork(source, name: file.deletingPathExtension().lastPathComponent, placement: placement)
            worker.status = "Artwork imported into the active design."
        }
    }

    func openCopyEditor() {
        guard let job else { return }
        let panel = job.artworkRect
        copyText = ""
        copyForFamily = false
        copyX = (panel.minX + panel.width * 0.05) / pt
        copyY = (panel.minY + panel.height * 0.66) / pt
        copyWidth = panel.width * 0.9 / pt
        copyHeight = panel.height * 0.28 / pt
        copyPointSize = 7
        worker.error = nil
        showingCopy = true
    }

    func exportComparison() {
        guard let job else { return }
        let source = project
        let selected = job.variants.filter { comparison.contains($0.id) }
        worker.perform("Building the comparison PDF…") { folder in
            let records = try selected.enumerated().map { offset, variant in
                let path = folder.appendingPathComponent("version-\(offset).pdf")
                let snapshot = source.nadeauSnapshot(for: variant.id, guides: false)
                try VectorExporter.data(snapshot, format: .pdf).write(to: path)
                return ["name": variant.sku.isEmpty ? variant.name : "\(variant.name) · \(variant.sku)", "path": path.path]
            }
            try await worker.run("checks", folder: folder, request: ["operation": "comparison", "variants": records])
            struct Comparison: Decodable { let path: String }
            let result = try worker.read(Comparison.self, in: folder)
            let path = try ProductionCheckWorker.containedFile(result.path, in: folder)
            let url = try await NadeauWorker.save(Data(contentsOf: path), name: "NADEAU-comparison.pdf", type: .pdf)
            worker.status = "Saved \(url.lastPathComponent)"
        }
    }

    func runPressCheck() {
        guard ready, let spec = project.production else { return }
        let source = project
        worker.perform("Sending the active design to local PressCheck…") { _ in
            let svg = try ProductionSVGExporter.data(source, spec: spec)
            pressCheck = try await ProductionCheckWorker.check(svg: svg, filename: "NADEAU-production.svg", job: spec.jobData())
            check = nil
        }
    }

    func exportProof() {
        guard ready, let spec = project.production else { return }
        let source = project
        worker.perform("Rendering full-scale RGB proof…") { folder in
            let draft = try ProductionPDFDraftExporter.draft(source, spec: spec)
            let input = folder.appendingPathComponent("proof.pdf")
            try draft.data.write(to: input)
            try await runChecks(folder: folder, path: input, operation: "preflight", expected: expectedPDF(spec, proof: true))
            guard let check, !check.findings.contains(where: { $0.severity == "error" }) else {
                throw NadeauError.message("The rendered proof failed its print-dimension or color check. Review the findings.")
            }
            let url = try await NadeauWorker.save(draft.data, name: "NADEAU-RGB-proof.pdf", type: .pdf)
            worker.status = "Saved \(url.lastPathComponent)"
        }
    }

    var hasPlacedImages: Bool {
        let hidden = document.hierarchyIndex.hidden
        return project.shapes.contains { $0.kind == .image && !hidden.contains($0.id) }
    }

    func exportMixedCMYK() {
        let snapshot = project
        worker.perform("Converting and checking the mixed-artwork CMYK PDF…") { folder in
            guard let spec = snapshot.production, spec.colorPolicy == .cmyk, let pdf = spec.pdf,
                  pdf.target == .cmykPDF, let descriptor = pdf.iccProfile,
                  let icc = snapshot.productionICCProfile else {
                throw NadeauError.message("In Production Setup, choose CMYK required and CMYK PDF. Import the printer ICC profile, enter the output condition, and save the setup.")
            }
            _ = try pdf.validated(requireProfile: true)
            _ = try ProductionICCProfile.validate(icc, expected: descriptor)
            let draft = try ProductionPDFDraftExporter.draft(snapshot, spec: spec)
            let input = folder.appendingPathComponent("draft.pdf")
            let profile = folder.appendingPathComponent("printer.icc")
            try draft.data.write(to: input)
            try icc.write(to: profile)
            let settings = try JSONSerialization.jsonObject(with: spec.jobData())
            try await worker.run("checks", folder: folder, request: ["operation": "press_pdf", "path": input.path,
                                                                    "icc_path": profile.path, "spec": settings])
            struct Export: Decodable { let path: String; let sha256: String }
            let receipt = try worker.read(Export.self, in: folder)
            let result = try ProductionCheckWorker.containedFile(receipt.path, in: folder)
            let data = try NadeauWorker.readFile(result, size: 200_000_000)
            guard NadeauJob.hash(data) == receipt.sha256 else { throw ProductionPDFError.invalidResult }
            check = try worker.read(NadeauCheckResult.self, in: folder)
            pressCheck = nil
            let url = try await NadeauWorker.save(data, name: "NADEAU-CMYK-production.pdf", type: .pdf)
            worker.status = "Saved \(url.lastPathComponent)"
        }
    }

    func openProductionSetup() {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { session.showProductionSetup = true }
    }

    func checkPDF() {
        guard let spec = project.production else { return }
        worker.perform("Checking the production PDF…") { folder in
            let file = try await NadeauWorker.openFile(types: [.pdf])
            try await runChecks(folder: folder, path: file, operation: "preflight", expected: expectedPDF(spec))
        }
    }

    func decodeDesign() {
        guard ready, let spec = project.production else { return }
        let snapshot = project
        worker.perform("Decoding symbols from the artwork…") { folder in
            let draft = try ProductionPDFDraftExporter.draft(snapshot, spec: spec)
            let file = folder.appendingPathComponent("artwork.pdf")
            try draft.data.write(to: file)
            try await runChecks(folder: folder, path: file, operation: "decode", expected: payloads)
        }
    }

    func decodeFile() {
        worker.perform("Decoding file…") { folder in
            let file = try await NadeauWorker.openFile(types: [.image, .pdf])
            try await runChecks(folder: folder, path: file, operation: "decode", expected: payloads)
        }
    }

    var payloads: [String] { expectedCodes.split(whereSeparator: \.isNewline).map(String.init) }

    func expectedPDF(_ spec: ProductionSpec, proof: Bool = false) -> [String: Any] {
        var expected: [String: Any] = ["trim_width_mm": spec.trimWidthMM, "trim_height_mm": spec.trimHeightMM,
                                       "bleed_mm": spec.bleedMM, "color_policy": proof ? "review_rgb" : spec.colorPolicy.rawValue]
        if !proof, spec.colorPolicy == .cmyk, let pdf = spec.pdf {
            expected["icc_sha256"] = pdf.iccProfile?.sha256
            if !pdf.outputConditionIdentifier.isEmpty { expected["output_condition_identifier"] = pdf.outputConditionIdentifier }
        }
        return expected
    }

    func runChecks(folder: URL, path: URL, operation: String, expected: Any) async throws {
        try await worker.run("checks", folder: folder, request: ["operation": operation, "path": path.path, "expected": expected])
        check = try worker.read(NadeauCheckResult.self, in: folder)
        pressCheck = nil
    }
}
