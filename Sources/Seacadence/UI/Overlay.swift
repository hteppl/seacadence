import AppKit
import SwiftUI

private final class RecordingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class OverlayHost: NSHostingView<OverlayView> {
    weak var overlay: Overlay?
    var listening = false {
        didSet {
            if oldValue != listening { window?.invalidateCursorRects(for: self) }
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var needsPanelToBecomeKey: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if listening, bounds.contains(convert(point, from: superview)) { return self }
        return super.hitTest(point)
    }

    override func resetCursorRects() {
        let grip = OverlayDrag.grip
        guard listening, bounds.width > grip, bounds.height > grip else { return super.resetCursorRects() }
        let y = isFlipped ? bounds.maxY - grip : bounds.minY
        let cursor: NSCursor
        if #available(macOS 15, *) {
            cursor = .frameResize(position: .bottomRight, directions: .all)
        } else {
            cursor = .crosshair
        }
        let edge = bounds.maxX - grip
        let otherY = isFlipped ? bounds.minY : y + grip
        addCursorRect(CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width - grip, height: bounds.height),
                      cursor: .openHand)
        addCursorRect(CGRect(x: edge, y: otherY, width: grip, height: bounds.height - grip), cursor: .openHand)
        addCursorRect(CGRect(x: edge, y: y, width: grip, height: grip), cursor: cursor)
    }

    override func mouseDown(with event: NSEvent) {
        guard listening, let window else { return super.mouseDown(with: event) }
        overlay?.beginDrag(at: window.convertPoint(toScreen: event.locationInWindow))
    }

    override func mouseDragged(with event: NSEvent) {
        guard listening else { return super.mouseDragged(with: event) }
        overlay?.drag(to: NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        guard listening else { return super.mouseUp(with: event) }
        overlay?.finishDrag()
    }
}

@MainActor
final class Overlay: NSObject {
    private var panel: NSPanel?
    private let defaults: UserDefaults
    private var placement: OverlayPlacement
    private var gesture: OverlayDrag?
    private var baseSize: CGSize?
    private var minimum = CGSize.zero
    private var recording = false
    private var expanded = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        placement = OverlayPlacement.load(from: defaults)
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    func containsMouse() -> Bool {
        guard let panel, panel.isVisible, (panel.contentView as? OverlayHost)?.listening == true else { return false }
        return panel.frame.contains(NSEvent.mouseLocation)
    }

    static func size(for phase: Dictation.Phase, mode: RecordingOverlay, expanded: Bool = false) -> NSSize? {
        switch phase {
        case .idle: return nil
        // Recovery and review still need the user's attention in Hidden mode.
        case .review: return NSSize(width: 416, height: 196)
        case .needsCopy: return NSSize(width: 354, height: 46)
        case .error: return NSSize(width: 330, height: 46)
        case .listening, .processing, .editing:
            let width: CGFloat
            switch mode {
            case .hidden: return nil
            case .waveform: width = expanded ? 253 : 164
            case .lastThreeWords: width = 232
            case .lastFiveWords: width = 292
            case .lastEightWords: width = 368
            }
            return NSSize(width: width, height: 46)
        }
    }

    func update(_ dictation: Dictation) {
        // A key release or Esc may arrive before the mouse button goes up.
        finishDrag()
        if dictation.phase == .listening {
            expanded = dictation.handsFree || dictation.editingSelection || dictation.deferredInput
        }
        baseSize = Self.size(for: dictation.phase, mode: dictation.recordingOverlay, expanded: expanded)
        guard let baseSize else {
            panel?.orderOut(nil)
            return
        }
        let window = panel ?? makePanel(dictation)
        panel = window
        Self.configure(window, for: dictation.phase)
        switch dictation.phase {
        case .listening, .processing, .editing: recording = true
        default: recording = false
        }
        minimum = baseSize
        if recording && dictation.recordingOverlay.wordLimit > 0 { minimum.width = 180 }
        positionPanel()
        window.orderFrontRegardless()
    }

    static func configure(_ window: NSPanel, for phase: Dictation.Phase) {
        (window.contentView as? OverlayHost)?.listening = phase == .listening
        window.ignoresMouseEvents = phase == .processing || phase == .editing
    }

    @objc private func screensChanged(_ notification: Notification) {
        finishDrag()
        positionPanel()
    }

    private func positionPanel() {
        guard let panel, let baseSize, let screen = placement.screen(in: OverlayScreen.available) else { return }
        panel.setFrame(placement.frame(for: baseSize, on: screen, recording: recording, minimum: minimum), display: true)
    }

    fileprivate func beginDrag(at point: CGPoint) {
        guard let panel else { return }
        gesture = OverlayDrag(initial: panel.frame, start: point)
    }

    fileprivate func drag(to point: CGPoint) {
        guard let panel, let gesture,
              let screen = gesture.screen(at: point, in: OverlayScreen.available) else { return }
        let frame = gesture.frame(at: point, on: screen, minimum: minimum)
        guard frame != panel.frame else { return }
        panel.setFrame(frame, display: true)
        placement.remember(frame, on: screen, resized: gesture.resizing)
    }

    fileprivate func finishDrag() {
        guard gesture != nil else { return }
        gesture = nil
        placement.save(to: defaults)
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
        window.becomesKeyOnlyIfNeeded = true
        window.isMovable = false
        window.isReleasedWhenClosed = false
        let content = OverlayHost(rootView: OverlayView(dictation: dictation))
        content.overlay = self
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
                let compact = dictation.recordingOverlay.wordLimit > 0
                Wave(dictation: dictation, compact: compact)
                if compact {
                    let words = dictation.recentWords
                    GeometryReader { area in
                        Text(verbatim: words.isEmpty ? "Listening…" : words)
                            .foregroundColor(words.isEmpty ? Theme.soft : Theme.ink)
                            .lineLimit(max(1, Int((area.size.height - 16) / 17))).truncationMode(.head)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    }
                    recordingMode.labelStyle(.iconOnly).fixedSize()
                } else {
                    recordingMode.fixedSize()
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
                Text(dictation.copyReason ?? "Couldn’t insert final text")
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
        .padding(.leading, 16)
        .padding(.trailing, dictation.phase == .listening ? 22 : 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .font(.system(size: 13))
        .foregroundColor(Theme.ink)
        .background(Theme.paper, in: shape)
        .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
        .overlay(alignment: .bottomTrailing) {
            if dictation.phase == .listening {
                Path { path in
                    path.move(to: CGPoint(x: 1, y: 9))
                    path.addLine(to: CGPoint(x: 9, y: 1))
                    path.move(to: CGPoint(x: 6, y: 10))
                    path.addLine(to: CGPoint(x: 10, y: 6))
                }
                .stroke(Theme.soft.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .frame(width: 11, height: 11)
                .padding([.trailing, .bottom], 9)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder private var recordingMode: some View {
        if dictation.editingSelection {
            Label("Voice edit", systemImage: "pencil").foregroundColor(Theme.blue)
        } else if dictation.deferredInput {
            Label("On release", systemImage: "clock")
                .foregroundColor(Theme.care).help("Live input is unavailable here. Finish dictating to insert or copy.")
        } else if dictation.handsFree {
            Label("Hands-free", systemImage: "lock.open").foregroundColor(Theme.blue)
        }
    }

    private var dismiss: some View {
        Button { dictation.cancel() } label: { Image(systemName: "xmark") }
            .buttonStyle(.plain).foregroundColor(Theme.soft).accessibilityLabel("Dismiss")
    }
}

private struct Wave: View {
    @ObservedObject var dictation: Dictation
    let compact: Bool
    @State private var history = [Double](repeating: 0, count: 17)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if compact {
                bars(width: 3, amplitude: 17)
            } else {
                GeometryReader { area in
                    bars(width: max(3, min(9, area.size.width / 42)), amplitude: max(23, area.size.height - 23))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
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

    private func bars(width: CGFloat, amplitude: CGFloat) -> some View {
        HStack(spacing: compact ? 2 : width) {
            ForEach(history.indices.suffix(compact ? 5 : 17), id: \.self) { i in
                Capsule().fill(Theme.blue).frame(width: width, height: 5 + amplitude * history[i])
            }
        }
    }
}
