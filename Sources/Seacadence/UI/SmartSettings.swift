import SwiftUI

struct SmartSettings: View {
    @ObservedObject var model: SmartModel
    @State private var confirmRemoval = false

    var body: some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Qwen3.5-2B").fontWeight(.medium)
                Text(detail)
                    .font(.system(size: 12)).foregroundColor(Theme.soft)
                    .fixedSize(horizontal: false, vertical: true)
                if case .downloading(let fraction) = model.phase {
                    ProgressView(value: fraction).tint(Theme.blue)
                        .accessibilityLabel("Model download")
                }
                if let error = model.error {
                    Text(error).font(.system(size: 12)).foregroundColor(Theme.care)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            controls.fixedSize()
        }
        .padding(.vertical, 11)
        .alert("Remove Qwen3.5-2B?", isPresented: $confirmRemoval) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) { Task { await model.remove() } }
        } message: {
            Text("Smart formatting will be unavailable until you download the model again.")
        }
    }

    private var detail: String {
        switch model.phase {
        case .idle:
            model.isInstalled ? "Installed on this Mac · 1.28 GB" : "Optional 1.28 GB download from Hugging Face. Smart runs offline."
        case .checking: "Checking the local model…"
        case .downloading(let fraction): "Downloading 1.28 GB · \(Int(fraction * 100))%"
        case .validating: "Verifying the download…"
        case .removing: "Removing the model…"
        }
    }

    @ViewBuilder private var controls: some View {
        switch model.phase {
        case .idle:
            if model.hasFile {
                Button("Remove…") { confirmRemoval = true }.buttonStyle(.plainGray)
            }
            if !model.isInstalled {
                Button("Download") { Task { await model.download() } }.buttonStyle(.plainGray)
            }
        case .downloading, .validating:
            Button("Cancel") { model.cancel() }.buttonStyle(.textLink)
        case .checking, .removing:
            ProgressView().controlSize(.small)
        }
    }
}
