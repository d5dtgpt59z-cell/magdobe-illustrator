import SwiftUI

struct QuickTourStep {
    let title: String
    let detail: String
    let icon: String
}

struct QuickTourView: View {
    let title: String
    let steps: [QuickTourStep]
    let finishTitle: String?
    let onClose: () -> Void
    let onFinish: (() -> Void)?
    @State private var page = 0

    var body: some View {
        if steps.indices.contains(page) {
            let step = steps[page]
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Close Tour", systemImage: "xmark", action: onClose)
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .keyboardShortcut(.cancelAction)
                }
                Divider()
                HStack(alignment: .top, spacing: 16) {
                    Image(systemName: step.icon)
                        .font(.system(size: 29, weight: .medium)).foregroundStyle(PaperTexture.accent)
                        .frame(width: 60, height: 60)
                        .background(PaperTexture.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 16))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Step \(page + 1) of \(steps.count)")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(step.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                        Text(step.detail).font(.body).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(minHeight: 100, alignment: .topLeading)
                HStack(spacing: 10) {
                    Text("© 2026 Built By Magnus").font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 10)
                    Button("Back") { page -= 1 }.disabled(page == 0)
                    if page == steps.count - 1 {
                        Button(finishTitle ?? "Done", action: onFinish ?? onClose)
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    } else {
                        Button("Next") { page += 1 }
                            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 500)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.13)))
            .tint(PaperTexture.accent)
            .accessibilityElement(children: .contain)
        }
    }
}
