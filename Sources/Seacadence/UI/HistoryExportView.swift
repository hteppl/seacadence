import SwiftUI
import UniformTypeIdentifiers

struct HistoryExportView: View {
    let store: ActivityStore
    let export: HistoryExport
    @State var content: String? = nil
    let close: () -> Void

    @State private var format = HistoryExport.Format.text
    @State private var confirmed = false
    @State private var saving = false
    @State private var savedName: String?
    @State private var error: String?
    @State private var preview = PreviewReference()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Export history").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                let count = export.entries.count
                Text(count == 1 ? "1 dictation" : "\(count.formatted()) dictations")
                    .foregroundColor(Theme.soft).monospacedDigit()
                Spacer()
                Segments(items: HistoryExport.Format.allCases, current: format) { choice in
                    guard choice != format else { return }
                    confirmed = false
                    content = nil
                    error = nil
                    savedName = nil
                    format = choice
                } label: { Text($0.rawValue) }
                .frame(width: 186)
                .disabled(saving)
            }
            Text("Includes all saved dictations, even those hidden by search.").foregroundColor(Theme.soft)
            Group {
                if let content {
                    ExportText(content: content, format: format, reference: preview).id(format)
                } else if error == nil {
                    ProgressView("Preparing preview…").controlSize(.small)
                } else {
                    Text("Preview unavailable").foregroundColor(Theme.soft)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 80, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line))
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true)
                Text("Anyone with this unencrypted file can read your private dictations. Deleting entries from History won’t delete the file. Share it with care.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundColor(Theme.care)
            if let error {
                Text(error).foregroundColor(Theme.care).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if let savedName {
                    Label("Saved \(savedName)", systemImage: "checkmark.circle.fill")
                        .foregroundColor(Theme.safe).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Done", action: close).buttonStyle(.primary).keyboardShortcut(.defaultAction)
                } else {
                    Toggle("I understand and want to save this file.", isOn: $confirmed)
                        .toggleStyle(.checkbox).disabled(content == nil)
                    Spacer()
                    if saving { ProgressView().controlSize(.small) }
                    Button("Cancel", action: close).buttonStyle(.plainGray).keyboardShortcut(.cancelAction)
                    Button("Save…") { Task { await save() } }
                        .buttonStyle(.primary).disabled(!confirmed || content == nil)
                }
            }
            .disabled(saving)
        }
        .padding(20)
        .font(.system(size: 13))
        .foregroundColor(Theme.ink)
        .task(id: format) {
            guard content == nil else { return }
            let requested = format
            let render = Task.detached(priority: .userInitiated) { [export] in
                try export.content(for: requested)
            }
            do {
                let rendered = try await withTaskCancellationHandler {
                    try await render.value
                } onCancel: { render.cancel() }
                if !Task.isCancelled, format == requested { content = rendered }
            } catch {
                if !Task.isCancelled, format == requested {
                    self.error = "Couldn’t prepare this format. Try the other format or reopen the export."
                }
            }
        }
    }

    private func save() async {
        guard confirmed, !saving, let content, let window = preview.view?.window else { return }
        saving = true
        defer { saving = false }
        error = nil
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .text ? .plainText : .json]
        panel.nameFieldStringValue = "Seacadence History.\(format.fileExtension)"
        panel.message = "Choose a private folder. Cloud folders may sync this unencrypted file to other devices or share it with others."
        guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url,
              preview.view?.window === window else { return }
        guard store.canSave(export, to: url) else {
            error = "History changed or this file is reserved. Reopen the export or choose a different file."
            return
        }
        do {
            // Write the exact preview, even if a new dictation arrived while choosing a folder.
            try await Task.detached(priority: .userInitiated) { try HistoryExport.write(content, to: url) }.value
            savedName = url.lastPathComponent
        } catch {
            self.error = "Couldn’t save the file. Check available space or choose a different folder."
        }
    }
}

@MainActor
private final class PreviewReference {
    weak var view: NSTextView?
}

private struct ExportText: NSViewRepresentable {
    let content: String
    let format: HistoryExport.Format
    let reference: PreviewReference

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let text = scroll.documentView as? NSTextView {
            reference.view = text
            text.isEditable = false
            text.isRichText = false
            text.drawsBackground = false
            text.textContainerInset = NSSize(width: 7, height: 10)
            text.font = format == .json ? .monospacedSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 13)
            text.textColor = .labelColor
            text.string = content
            text.setAccessibilityLabel("Export preview")
        }
        return scroll
    }

    // The snapshot is immutable. Changing the format creates a new text view.
    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}
