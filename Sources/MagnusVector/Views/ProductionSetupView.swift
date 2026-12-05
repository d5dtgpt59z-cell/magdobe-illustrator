import SwiftUI

struct ProductionSetupView: View {
    @ObservedObject var session: EditorSession
    let project: VectorProject
    private let hasPackagingImages: Bool
    @State private var spec: ProductionSpec
    @State private var iccProfile: Data?
    @State private var importingICC = false
    @State private var inches = false
    @State private var showPrinterDetails = false
    @State private var showQuickTour = false
    @State private var profiles = ProductionProfiles.load()
    @State private var message: String?
    @State private var messageIsError = false
    @StateObject private var workflow = ProductionWorkflowStore()
    @Environment(\.dismiss) private var dismiss

    init(session: EditorSession, project: VectorProject) {
        self.session = session; self.project = project
        if project.nadeau != nil {
            let hierarchy = project.hierarchyIndex
            hasPackagingImages = project.shapes.contains { shape in
                let role = hierarchy.productionRoles[shape.id]
                return shape.kind == .image && !hierarchy.hidden.contains(shape.id)
                    && (role == nil || role == .artwork || role == .barcode)
            }
        } else {
            hasPackagingImages = false
        }
        _spec = State(initialValue: project.production ?? ProductionSpec())
        _iccProfile = State(initialValue: project.productionICCProfile)
    }
    private var valid: Bool { (try? spec.validated()) != nil }
    private var controlsBusy: Bool { workflow.busy || workflow.choosingDestination || importingICC }
    private var pdfConfigured: Bool {
        guard let settings = spec.pdf, (try? settings.validated(requireProfile: true)) != nil,
              let iccProfile else { return false }
        return !iccProfile.isEmpty && iccProfile.count <= ProductionICCProfile.maximumBytes
    }
    private var imagePDFConfigured: Bool {
        spec.colorPolicy == .cmyk && spec.pdf?.target == .cmykPDF && pdfConfigured
    }
    private var deliveryIssue: String? {
        do {
            if project.nadeau != nil { _ = try spec.layout(for: project) }
            else { _ = try spec.validated() }
            return nil
        } catch { return error.localizedDescription }
    }
    private var unit: String { inches ? "in" : "mm" }
    private func length(_ key: WritableKeyPath<ProductionSpec, Double>) -> Binding<Double> {
        Binding(get: { spec[keyPath: key] / (inches ? 25.4 : 1) }, set: { spec[keyPath: key] = $0 * (inches ? 25.4 : 1) })
    }
    var body: some View {
        ZStack {
            workspace.disabled(showQuickTour).accessibilityHidden(showQuickTour)
            if showQuickTour {
                Color.black.opacity(0.18).accessibilityHidden(true)
                printTour.padding(24)
            }
        }
        .frame(width: 900, height: 790)
        .background(PaperTexture.surface).preferredColorScheme(.light).tint(PaperTexture.accent)
        .interactiveDismissDisabled(controlsBusy || showQuickTour)
        .onChange(of: spec) { old, next in
            workflow.clearReceipts()
            message = nil
            var priorRequirements = old; priorRequirements.supplierConfirmed = next.supplierConfirmed
            if old.supplierConfirmed, priorRequirements != next { spec.supplierConfirmed = false }
        }
        .onDisappear { workflow.cancel() }
    }
    private var workspace: some View {
        let issue = deliveryIssue
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Print Workspace", systemImage: "printer").font(.title2.bold())
                    Text(hasPackagingImages
                         ? "Check the artwork at print size and save the printer settings for your box."
                         : "Check the artwork at print size, then save a PDF using your printer’s color profile.")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    NSApp.keyWindow?.makeFirstResponder(nil)
                    showQuickTour = true
                } label: {
                    Label("Quick Tour", systemImage: "questionmark.circle")
                }.disabled(controlsBusy)
            }
            Divider()
            ScrollView {
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 16) {
                        dimensionFields
                        ProductionPDFSettingsView(settings: $spec.pdf, profileData: $iccProfile, importing: $importingICC)
                            .disabled(controlsBusy)
                        if hasPackagingImages { packagingImagePDF }
                        printerDetails
                    }.frame(maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 14) {
                        operationResults
                        ProductionPreviewView(project: project, spec: spec)
                        if issue == nil { Text(placementDescription).font(.caption).foregroundStyle(.secondary) }
                    }.frame(width: 310)
                }.padding(.trailing, 8)
            }
            if let message { Text(message).font(.caption).foregroundStyle(messageIsError ? .red : .secondary).textSelection(.enabled) }
            if let issue { Label(issue, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(.red) }
            Divider()
            actions(canDeliver: issue == nil)
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    private var printTour: some View {
        let saveInstructions = hasPackagingImages
            ? "Use CMYK PDF mode and click Save Printer Setup. Open Nadeaumatic → Save → Save print PDF with images. Ghostscript applies your profile and Magdobe checks the PDF before saving. Ask your printer to approve a physical proof."
            : "Click Save Print PDF. Ghostscript applies your printer profile and Magdobe checks the PDF before saving. Ask your printer to approve a physical proof."
        return QuickTourView(
            title: "Prepare a print file",
            steps: [
                QuickTourStep(title: "Check the file",
                              detail: "Set the printed size and bleed, then click Check File. PressCheck checks the artwork locally and lists issues to review.",
                              icon: "checkmark.shield"),
                QuickTourStep(title: "Choose the printer’s profile",
                              detail: "Use Choose Printer Profile to import the printer’s CMYK ICC file. Enter the printer condition ID from the same specifications.",
                              icon: "slider.horizontal.3"),
                QuickTourStep(title: "Save the print PDF", detail: saveInstructions, icon: "arrow.down.document")
            ],
            finishTitle: "Done",
            onClose: { showQuickTour = false },
            onFinish: { showQuickTour = false }
        )
    }
    private var placementDescription: String {
        if project.nadeau != nil { return "The dieline stays at its imported scale." }
        if spec.placement == .fitTrim { return "Fit within trim keeps the entire artboard visible. Review any unprinted margins." }
        return "Fill through bleed scales and centers the artboard. Artwork outside the bleed edge is cropped in the print copy."
    }
    private var printerDetails: some View {
        DisclosureGroup(isExpanded: $showPrinterDetails) {
            VStack(alignment: .leading, spacing: 14) {
                jobFields
                requirementFields
                profileFields
                ProductionAssistantView(spec: Binding(get: { spec }, set: { spec = preservingDieline($0) }))
            }.padding(.top, 10)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text("Printer Details").font(.headline)
                Text(spec.supplierConfirmed ? "Requirements confirmed by supplier" : "Requirements awaiting supplier confirmation")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(controlsBusy)
    }
    private var packagingImagePDF: some View {
        VStack(alignment: .leading, spacing: 7) {
            if spec.colorPolicy != .cmyk || spec.pdf?.target == .pdfx4 {
                Button("Use CMYK PDF for this box") {
                    spec.colorPolicy = .cmyk
                    if spec.pdf?.target == .pdfx4 { spec.pdf?.target = .cmykPDF }
                }.help("Set the color requirement and PDF format for a box with placed images")
            }
            Text("Save Printer Setup with the printer profile, condition ID and CMYK PDF selected.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Open Nadeaumatic → Save → Save print PDF with images…")
                .font(.callout.weight(.medium))
        }.disabled(controlsBusy)
    }
    @ViewBuilder private var operationResults: some View {
        if workflow.busy {
            ProgressView()
            Text(workflow.stage).font(.callout)
            Text("\(workflow.completed.formatted()) / \(workflow.total.formatted()) objects prepared")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let error = workflow.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        if let url = workflow.savedURL {
            Label("Saved \(url.lastPathComponent)", systemImage: "checkmark.circle").foregroundStyle(.green)
            Button("Show in Finder") { workflow.reveal(url) }
        }
        if let result = workflow.result { ProductionReportSummary(result: result, open: workflow.openReport) }
        if let result = workflow.pdfResult { ProductionPDFReportSummary(result: result, open: workflow.openPDFReport) }
        if let directory = workflow.pdfArtifacts {
            DisclosureGroup("PDF Working Files") {
                Button("Show in Finder") { workflow.reveal(directory) }
                    .help("Reveal the draft, color profile copy, job and validation output")
            }.font(.caption)
        }
    }
    private func actions(canDeliver: Bool) -> some View {
        let canSavePDF = canDeliver && pdfConfigured
        let emphasizeSave = canSavePDF && workflow.result.map { $0.report.status != "fail" } == true
        return HStack(spacing: 10) {
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(controlsBusy)
            Spacer()
            if workflow.busy {
                Button("Cancel") { workflow.cancel() }
            } else {
                Menu("More") {
                    if !hasPackagingImages {
                        Button("Save Setup") { saveSetup() }.disabled(!valid)
                    }
                    Button("Save Editable Print SVG…") { workflow.export(project: project, spec: spec) }.disabled(!canDeliver)
                }.disabled(controlsBusy)
                if hasPackagingImages {
                    checkButton(canDeliver: canDeliver).buttonStyle(.bordered)
                    Button("Save Printer Setup") { saveSetup() }.buttonStyle(.borderedProminent)
                        .disabled(!valid || controlsBusy)
                        .help("Store the printer settings in this carton project")
                } else if emphasizeSave {
                    checkButton(canDeliver: canDeliver).buttonStyle(.bordered)
                    savePDFButton(enabled: canSavePDF).buttonStyle(.borderedProminent)
                } else {
                    checkButton(canDeliver: canDeliver).buttonStyle(.borderedProminent)
                    savePDFButton(enabled: canSavePDF).buttonStyle(.bordered)
                }
            }
        }
    }
    private func checkButton(canDeliver: Bool) -> some View {
        Button("Check File") { workflow.check(project: project, spec: spec) }
            .disabled(!canDeliver || controlsBusy)
            .help("Check the artwork and its production requirements locally with PressCheck")
    }
    private func savePDFButton(enabled: Bool) -> some View {
        Button("Save Print PDF…") {
            if let iccProfile { workflow.exportPDF(project: project, spec: spec, icc: iccProfile) }
        }
        .disabled(!enabled || controlsBusy)
        .help(pdfConfigured ? "Apply the printer profile and check the PDF before saving" : "Choose a printer profile and enter its condition ID first")
    }
    private var jobFields: some View {
        GroupBox("Job") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Job name", text: $spec.name).textFieldStyle(.roundedBorder).help("Name this production job")
                Picker("Workflow", selection: $spec.workflow) {
                    Text("Trading card").tag(ProductionSpec.Workflow.tradingCard)
                    Text("Packaging").tag(ProductionSpec.Workflow.packaging)
                }.disabled(project.nadeau != nil).help("Choose the rule context; structural packaging still requires an approved dieline")
                Text("Confirm the default dimensions and limits with your supplier.").font(.caption).foregroundStyle(.secondary)
            }.padding(8)
        }.disabled(controlsBusy)
    }
    private var dimensionFields: some View {
        GroupBox("Physical size and placement") {
            VStack(alignment: .leading, spacing: 12) {
                Picker("Display units", selection: $inches) { Text("Millimeters").tag(false); Text("Inches").tag(true) }.pickerStyle(.segmented)
                    .help("Display dimensions in inches or millimeters; the project stores millimeters")
                HStack { dimension("Trim W", key: \.trimWidthMM); dimension("Trim H", key: \.trimHeightMM) }.disabled(project.nadeau != nil)
                HStack { dimension("Bleed", key: \.bleedMM); dimension("Safe inset", key: \.safeMM) }
                Picker("Artwork placement", selection: $spec.placement) {
                    Text("Fit within trim").tag(ProductionSpec.Placement.fitTrim)
                    Text("Fill through bleed · crop").tag(ProductionSpec.Placement.fillBleed)
                }.disabled(project.nadeau != nil).help("Both choices preserve the aspect ratio. The original paths and artboard stay unchanged.")
                Picker("Edge intent", selection: $spec.bleedIntent) {
                    Text("Full bleed").tag(ProductionSpec.BleedIntent.fullBleed)
                    Text("Intentional white border").tag(ProductionSpec.BleedIntent.whiteBorder)
                }.help("Tell preflight whether backgrounds must reach the bleed edge")
            }.padding(8)
        }.disabled(controlsBusy)
    }
    private func dimension(_ label: String, key: WritableKeyPath<ProductionSpec, Double>) -> some View {
        ProductionDimensionField(label: label, unit: unit, precision: inches ? 4 : 3, value: length(key))
    }
    private var requirementFields: some View {
        GroupBox("Printer requirements") {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Color requirement", selection: $spec.colorPolicy) {
                    Text("Review RGB / not confirmed").tag(ProductionSpec.ColorPolicy.reviewRGB)
                    Text("RGB accepted").tag(ProductionSpec.ColorPolicy.rgb)
                    Text("CMYK required").tag(ProductionSpec.ColorPolicy.cmyk)
                }.help("Use the color requirement in your supplier’s specifications")
                ProductionOptionalNumber(label: "Minimum text (pt)", value: $spec.minTextPT)
                ProductionOptionalNumber(label: "Minimum stroke (mm)", value: $spec.minStrokeMM)
                ProductionOptionalNumber(label: "Minimum raster PPI", value: $spec.minRasterPPI)
                Text("Leave unspecified limits blank. Vector paths do not have a raster PPI.").font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Required production roles") {
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading) {
                        ForEach(ProductionRole.allCases) { role in
                            Toggle(role.title, isOn: Binding(get: { spec.expectedRoles?.contains(role) ?? false }, set: { enabled in
                                var roles = spec.expectedRoles ?? []; roles.removeAll { $0 == role }; if enabled { roles.append(role) }; spec.expectedRoles = roles
                            })).toggleStyle(.checkbox).help("Require a named \(role.title.lowercased()) role in this job")
                        }
                    }.font(.caption)
                }
                Toggle("Requirements confirmed by supplier", isOn: $spec.supplierConfirmed).toggleStyle(.checkbox)
                    .help("Check only after your supplier confirms these requirements. AI proposals cannot confirm them.")
            }.padding(8)
        }.disabled(controlsBusy)
    }
    private var profileFields: some View {
        GroupBox("Custom printer profile") {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Profile name", text: optional(\.profileName)).textFieldStyle(.roundedBorder)
                    .help("Name your reusable local printer profile")
                TextField("Specification source / reference", text: optional(\.specSource)).textFieldStyle(.roundedBorder)
                    .help("Record the supplier document, URL or revision used for these settings")
                TextField("Printer notes", text: optional(\.printerNotes), axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
                    .help("Record stock, process, revisions and unconfirmed printer requirements")
                HStack {
                    Menu("Load Profile") {
                        ForEach(profiles) { profile in
                            Button(profile.spec.profileName ?? profile.spec.name) { loadProfile(profile) }
                        }
                    }.disabled(profiles.isEmpty).help("Load a saved profile; confirm it with the supplier for this job")
                    Button("Save Profile") { saveProfile() }.disabled(!valid || (spec.profileName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .help("Save this named printer profile locally for reuse")
                }
            }.padding(8)
        }.disabled(controlsBusy)
    }
    private func optional(_ key: WritableKeyPath<ProductionSpec, String?>) -> Binding<String> {
        Binding(get: { spec[keyPath: key] ?? "" }, set: { spec[keyPath: key] = $0.isEmpty ? nil : $0 })
    }
    private func saveSetup() {
        do {
            try session.applyProductionSpec(spec, iccProfile: iccProfile)
            if hasPackagingImages && imagePDFConfigured {
                message = "Printer setup saved. Open Nadeaumatic → Save → Save print PDF with images…"
            } else {
                message = "Production setup saved in this editable project. Save the project to keep it on disk."
            }
            messageIsError = false
        }
        catch { message = error.localizedDescription; messageIsError = true }
    }
    private func saveProfile() {
        do {
            var saved = spec; saved.supplierConfirmed = false
            if let descriptor = saved.pdf?.iccProfile {
                guard let iccProfile else { throw ProductionPDFError.missingProfile }
                try ProductionICCLibrary().save(iccProfile, descriptor: descriptor)
            }
            var updated = profiles
            if let index = updated.firstIndex(where: { $0.spec.profileName == spec.profileName }) { updated[index].spec = saved }
            else { updated.append(ProductionProfile(spec: saved)) }
            try ProductionProfiles.save(updated); profiles = updated
            message = "Custom printer profile saved on this Mac."; messageIsError = false
        } catch { message = error.localizedDescription; messageIsError = true }
    }
    private func loadProfile(_ profile: ProductionProfile) {
        var next = profile.spec; next.supplierConfirmed = false
        if let descriptor = next.pdf?.iccProfile {
            do { iccProfile = try ProductionICCLibrary().load(descriptor) }
            catch { iccProfile = nil }
        } else { iccProfile = nil }
        spec = preservingDieline(next)
    }

    private func preservingDieline(_ updated: ProductionSpec) -> ProductionSpec {
        guard let job = project.nadeau else { return updated }
        var fixed = updated
        fixed.workflow = .packaging
        fixed.trimWidthMM = job.trim.width / ProductionSpec.pointsPerMM
        fixed.trimHeightMM = job.trim.height / ProductionSpec.pointsPerMM
        fixed.placement = spec.placement
        return fixed
    }
}

private struct ProductionPDFReportSummary: View {
    let result: ProductionPDFResult
    let open: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(result.passed ? "Print PDF Checks Passed" : "Print PDF Needs Changes",
                  systemImage: result.passed ? "checkmark.circle" : "exclamationmark.circle")
                .font(.headline)
            ProductionFindings(findings: result.report.findings, limitations: result.report.limitations)
            if result.reportURL != nil { Button("Open PDF Report") { open() } }
        }
    }
}

/// Production actions must see the last typed value even before focus leaves the field.
/// Other editor numeric fields keep their established Return-to-commit behavior.
private struct ProductionDimensionField: View {
    let label: String
    let unit: String
    let precision: Int
    @Binding var value: Double
    @State private var draft = ""
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 6) {
            Text("\(label) (\(unit))").foregroundStyle(.secondary).font(.system(size: 11))
            TextField(label, text: $draft).multilineTextAlignment(.trailing).textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced)).focused($focused)
                .help("Enter \(label.lowercased()) in \(unit). Changes are used immediately; invalid input disables production actions.")
                .onChange(of: draft) { _, next in
                    guard focused else { return }
                    let parsed = Double(next)
                    value = parsed?.isFinite == true ? parsed! : -1
                }
                .onSubmit { focused = false }
        }.padding(.horizontal, 9).padding(.vertical, 7)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
            .onAppear { sync() }
            .onChange(of: value) { _, _ in if !focused { sync() } }
            .onChange(of: focused) { _, active in if !active, Double(draft)?.isFinite == true { sync() } }
    }
    private func sync() { draft = String(format: "%.*f", precision, value) }
}

private struct ProductionOptionalNumber: View {
    let label: String
    @Binding var value: Double?
    @State private var draft = ""
    var body: some View {
        HStack {
            Text(label).font(.caption)
            Spacer()
            TextField("Unspecified", text: $draft).frame(width: 105).textFieldStyle(.roundedBorder)
                .onChange(of: draft) { _, next in value = next.isEmpty ? nil : Double(next) ?? -1 }
                .onAppear { sync() }.onChange(of: value) { _, next in if Double(draft) != next { sync() } }
                .help("Leave blank if the supplier has not specified this limit")
        }
    }
    private func sync() { draft = value.map { SVGExporter.number($0) } ?? "" }
}

struct ProductionReportSummary: View {
    let result: ProductionCheckResult
    let open: () -> Void
    private var headline: String {
        switch result.report.status {
        case "pass_supported_checks": "File Checks Passed"
        case "fail": "File Needs Changes"
        case "incomplete": "File Check Needs More Information"
        case "review": "File Needs Review"
        default: "File Check Results"
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(headline, systemImage: result.report.status == "pass_supported_checks" ? "checkmark.circle" : "exclamationmark.circle")
                .font(.headline)
            ProductionFindings(findings: result.report.findings, limitations: result.report.limitations)
            if result.reportURL != nil { Button("Open Full Report") { open() } }
        }
    }
}

private struct ProductionFindings: View {
    let findings: [ProductionPreflightReport.Finding]
    let limitations: [String]

    var body: some View {
        let ordered = findings.enumerated().sorted { a, b in
            (priority(a.element.status), a.offset) < (priority(b.element.status), b.offset)
        }
        let keyFindings = ordered.filter { priority($0.element.status) < 4 }
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(keyFindings.prefix(5)), id: \.offset) { finding in
                Text(finding.element.message)
                    .font(.caption).textSelection(.enabled)
                    .foregroundStyle(finding.element.status == "fail" ? .red : .primary)
            }
            if !findings.isEmpty || !limitations.isEmpty {
                DisclosureGroup("Findings and Limits") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(ordered.prefix(50)), id: \.offset) { finding in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(finding.element.status.replacingOccurrences(of: "_", with: " ").capitalized)
                                    .font(.caption.bold())
                                Text(finding.element.ruleID).font(.caption2.monospaced()).foregroundStyle(.secondary)
                                Text(finding.element.message).font(.caption).textSelection(.enabled)
                            }
                        }
                        if findings.count > 50 {
                            Text("Open the full report to see all \(findings.count.formatted()) findings.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        ForEach(Array(limitations.enumerated()), id: \.offset) { _, limit in
                            Text(limit).font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(.top, 8)
                }
            }
        }
    }

    private func priority(_ status: String) -> Int {
        switch status {
        case "fail": 0
        case "requires_spec": 1
        case "review", "warn": 2
        case "unsupported": 3
        default: 4
        }
    }
}
