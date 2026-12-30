import AppKit
import SwiftUI

private final class RecordingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class OverlayHost: NSHostingView<OverlayView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class Overlay {
    private var panel: NSPanel?

    func update(_ dictation: Dictation) {
        guard dictation.phase != .idle else {
            panel?.orderOut(nil)
            return
        }
        let window = panel ?? makePanel(dictation)
        panel = window
        let reviewing = dictation.phase == .review
        let passive = dictation.busy && !reviewing
        window.ignoresMouseEvents = passive
        let width: CGFloat = reviewing ? 416 : passive ? (dictation.handsFree || dictation.editingSelection ? 253 : 164) : 330
        guard let screen = window.isVisible ? window.screen ?? NSScreen.main : NSScreen.main else { return }
        let area = screen.visibleFrame
        window.setFrame(NSRect(x: (area.midX - width / 2).rounded(), y: area.minY + 28,
                               width: width, height: reviewing ? 196 : 46), display: true)
        window.orderFrontRegardless()
    }

    func makePanel(_ dictation: Dictation) -> NSPanel {
        let window = RecordingPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                    backing: .buffered, defer: false)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        let content = OverlayHost(rootView: OverlayView(dictation: dictation))
        content.sizingOptions = []
        window.contentView = content
        return window
    }
}

private struct OverlayView: View {
    @ObservedObject var dictation: Dictation

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: dictation.phase == .review ? 16 : 23, style: .continuous)
        HStack(spacing: 10) {
            switch dictation.phase {
            case .idle: EmptyView()
            case .listening:
                Wave(dictation: dictation)
                if dictation.editingSelection {
                    Label("Voice edit", systemImage: "pencil").foregroundColor(Theme.blue)
                } else if dictation.handsFree {
                    Label("Hands-free", systemImage: "lock.open").foregroundColor(Theme.blue)
                }
            case .processing:
                ProgressView().controlSize(.small)
                Text("Finishing…")
            case .editing:
                ProgressView().controlSize(.small)
                Text("Editing…")
            case .review:
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(dictation.canReplace ? "Review edit" : "Selection unavailable · Copy instead")
                            .fontWeight(.semibold)
                        Spacer()
                        dismiss
                    }
                    ScrollView {
                        Text(verbatim: dictation.preview ?? "")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Button("Cancel") { dictation.cancel() }.buttonStyle(.textLink)
                        Spacer()
                        Button("Copy") { dictation.copyPreview() }.buttonStyle(.plainGray)
                        Button("Replace") { dictation.replaceSelection() }
                            .buttonStyle(.primary).disabled(!dictation.canReplace)
                    }
                }.padding(.vertical, 14)
            case .needsCopy:
                Text("Text wasn’t inserted")
                Spacer()
                Button("Copy") { dictation.copyLast() }.buttonStyle(.primary)
                dismiss
            case .error(let message):
                Image(systemName: "exclamationmark.triangle").foregroundColor(Theme.care)
                Text(message)
                Spacer()
                dismiss
            }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(.system(size: 13))
        .foregroundColor(Theme.ink)
        .background(Theme.paper, in: shape)
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
    }

    private var dismiss: some View {
        Button { dictation.cancel() } label: { Image(systemName: "xmark") }
            .buttonStyle(.plain).foregroundColor(Theme.soft).accessibilityLabel("Dismiss")
    }
}

private struct Wave: View {
    @ObservedObject var dictation: Dictation
    @State private var history = [Double](repeating: 0, count: 17)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 3) {
            ForEach(history.indices, id: \.self) { i in
                Capsule().fill(Theme.blue).frame(width: 3, height: 5 + 23 * history[i])
            }
        }
        .onReceive(dictation.$level) { level in
            let previous = history.last ?? 0
            let filtered = max(sqrt(level), previous * 0.62)
            history = Array(history.dropFirst()) + [filtered]
        }
        .animation(reduceMotion ? nil : .linear(duration: 0.045), value: history)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Listening")
    }
}
