import SwiftUI

struct EmptyCanvasActions: View {
    let draw: () -> Void
    let openProject: () -> Void
    let generate: () -> Void
    let makeBox: () -> Void
    let showTour: () -> Void
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Start here").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Hide start actions")
                .help("Hide start actions for this document")
            }
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    tile("Draw", hint: "Pick up a pencil", symbol: "pencil.line", action: draw)
                    tile("Open Project", hint: "Open a saved drawing", symbol: "folder", action: openProject)
                }
                GridRow {
                    tile("Draw with AI", hint: "Start with a prompt", symbol: "sparkles", action: generate)
                    tile("Make a Box", hint: "Open Nadeaumatic", symbol: "shippingbox", action: makeBox)
                }
            }
            Button(action: showTour) { Label("Quick Tour", systemImage: "play.circle") }
                .buttonStyle(.borderless)
        }
        .padding(14)
        .background(.background.opacity(0.38))
    }

    private func tile(_ title: String, hint: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(title).font(.callout.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .tint(PaperTexture.accent)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
    }
}
