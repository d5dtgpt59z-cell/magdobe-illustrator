import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ProductionPDFSettingsView: View {
    @Binding var settings: ProductionPDFSettings?
    @Binding var profileData: Data?
    @Binding var importing: Bool
    @State private var error: String?
    @State private var panel: NSOpenPanel?
    @State private var showDetails = false
    private var profileButtonTitle: String {
        if importing { return "Importing…" }
        return settings?.iccProfile == nil ? "Choose Printer Profile…" : "Change Printer Profile…"
    }
    private func field<T>(_ key: WritableKeyPath<ProductionPDFSettings, T>, fallback: T) -> Binding<T> {
        Binding(get: { settings?[keyPath: key] ?? fallback }, set: { value in
            var next = settings ?? ProductionPDFSettings(); next[keyPath: key] = value; settings = next
        })
    }
    var body: some View {
        GroupBox("Printer Color Profile") {
            VStack(alignment: .leading, spacing: 10) {
                if let descriptor = settings?.iccProfile {
                    Label(descriptor.name, systemImage: "doc.badge.gearshape")
                        .font(.callout.weight(.semibold)).textSelection(.enabled)
                    if profileData == nil {
                        Text("Reimport the matching printer profile to save a PDF.")
                            .font(.caption).foregroundStyle(.red)
                    }
                } else {
                    Text("You can check the file now. To save a Print PDF, choose the CMYK profile supplied by your printer.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(profileButtonTitle) { chooseProfile() }
                        .disabled(importing)
                        .help("Choose a CMYK printer profile in ICC or ICM format")
                    if importing { ProgressView().controlSize(.small) }
                }
                if let settings {
                    TextField("Printer condition ID", text: field(\.outputConditionIdentifier, fallback: ""))
                        .textFieldStyle(.roundedBorder)
                        .help("Enter the output condition identifier from the printer’s specifications")
                    if settings.iccProfile != nil, settings.outputConditionIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Enter the printer condition ID to enable Save Print PDF.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let error = settingsIssue(settings) {
                        Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                }
                DisclosureGroup("PDF Format and Color Options", isExpanded: $showDetails) {
                    detailFields.padding(.top, 8)
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            }.padding(8)
        }.onDisappear { panel?.cancel(nil) }
    }
    private var detailFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("PDF format", selection: field(\.target, fallback: .cmykPDF)) {
                Text("CMYK PDF").tag(ProductionPDFSettings.Target.cmykPDF)
                Text("PDF/X-4").tag(ProductionPDFSettings.Target.pdfx4)
            }
            TextField("Output condition description", text: field(\.outputCondition, fallback: "")).textFieldStyle(.roundedBorder)
                .help("Describe the intended press and stock condition for the PDF")
            TextField("Registry URL (optional)", text: field(\.registryName, fallback: "")).textFieldStyle(.roundedBorder)
            Picker("Rendering intent", selection: field(\.renderingIntent, fallback: .relativeColorimetric)) {
                ForEach(ProductionPDFSettings.Intent.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle("Black point compensation", isOn: field(\.blackPointCompensation, fallback: false)).toggleStyle(.checkbox)
            if let descriptor = settings?.iccProfile {
                Text("Profile fingerprint \(descriptor.sha256)").font(.caption2.monospaced()).textSelection(.enabled)
            }
            Text("The printer profile controls black generation. The PDF outlines text and includes process artwork and barcodes. Keep the production SVG for technical and finish layers.")
                .font(.caption).foregroundStyle(.secondary)
            Text("PDF/X-4 checks cover the supported generated vectors. Confirm printed color, ink limits and press approval with the supplier.")
                .font(.caption).foregroundStyle(.secondary)
            if settings != nil {
                Button("Clear PDF Settings") {
                    settings = nil; profileData = nil; error = nil
                }
            }
        }
    }
    private func settingsIssue(_ settings: ProductionPDFSettings) -> String? {
        do { _ = try settings.validated(); return nil }
        catch { return error.localizedDescription }
    }
    private func chooseProfile() {
        guard !importing else { return }
        let picker = NSOpenPanel(); picker.title = "Import Printer ICC Profile"
        let types = [UTType(filenameExtension: "icc"), UTType(filenameExtension: "icm")].compactMap { $0 }
        picker.allowedContentTypes = types.isEmpty ? [.data] : types
        picker.canChooseDirectories = false; picker.allowsMultipleSelection = false; picker.prompt = "Import"
        panel = picker; importing = true; error = nil
        NSApp.activate(ignoringOtherApps: true)
        picker.begin { response in
            Task { @MainActor in
                panel = nil
                guard response == .OK, let url = picker.url else { importing = false; return }
                do {
                    let imported = try await Task.detached(priority: .userInitiated) { try ProductionICCProfile.read(url) }.value
                    try ProductionICCLibrary().save(imported.0, descriptor: imported.1)
                    var next = settings ?? ProductionPDFSettings(); next.iccProfile = imported.1
                    profileData = imported.0; settings = next
                } catch { self.error = error.localizedDescription }
                importing = false
            }
        }
    }
}
