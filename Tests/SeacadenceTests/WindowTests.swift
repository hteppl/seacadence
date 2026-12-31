import SwiftUI
import Carbon.HIToolbox
import Testing
@testable import Seacadence

@MainActor
struct WindowTests {
    @Test(arguments: RecordingOverlay.allCases)
    func overlayHidesOnlyPassivePhases(_ mode: RecordingOverlay) {
        #expect(Overlay.size(for: .idle, mode: mode) == nil)
        for phase in [Dictation.Phase.listening, .processing, .editing] {
            for expanded in [false, true] {
                let size = Overlay.size(for: phase, mode: mode, expanded: expanded)
                #expect((size == nil) == (mode == .hidden))
            }
        }
        for phase in [Dictation.Phase.error("Try again"), .needsCopy, .review] {
            #expect(Overlay.size(for: phase, mode: mode) != nil)
        }
    }

    @Test func recordingPanelCannotTakeFocus() {
        _ = NSApplication.shared
        let panel = Overlay().makePanel(Dictation(worker: SpeechWorker()))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.canBecomeKey)
        #expect(!panel.canBecomeMain)
        #expect(!panel.hidesOnDeactivate)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_PREVIEWS"] != nil))
    func renderPreviews() throws {
        _ = NSApplication.shared
        let output = try #require(ProcessInfo.processInfo.environment["SEACADENCE_PREVIEWS"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let activity = ActivityStore(directory: folder)
        activity.setHistoryEnabled(true)
        activity.record(text: "Проверь, пожалуйста, GitHub Actions.", duration: 2.4, language: .ru, application: "TextEdit")
        activity.record(text: "Please review the latest pull request.", duration: 2.7, language: .en, application: "Notes")
        let model = AppModel(preferences: Preferences(entries: [
            .init(spoken: "Си Кейденс", written: "Seacadence"),
            .init(spoken: "Сирум", written: "Searoom"),
            .init(spoken: "гит хаб", written: "GitHub"),
            .init(spoken: "", written: "pull request"),
            .init(spoken: "икс код", written: "Xcode"),
        ]), activity: activity)
        let root = WindowView(model: model)
        let size = CGSize(width: 660, height: 640)
        try draw(root, size: CGSize(width: 660, height: 922), path: output + "/settings.png")
        let control = try #require(Shortcut(key: Int64(kVK_RightControl)))
        let other = AppModel(preferences: Preferences(shortcut: control), activity: activity)
        let key = DictationKey(model: other)
            .font(.system(size: 13)).foregroundColor(Theme.ink)
            .padding(.horizontal, 26).frame(width: 600, height: 100).background(Theme.paper)
        try draw(key, size: CGSize(width: 600, height: 100), path: output + "/control.png", dark: true)
        other.beginKeyCapture()
        defer { other.endKeyCapture() }
        try draw(key, size: CGSize(width: 600, height: 100), path: output + "/capture.png")
        other.endKeyCapture()
        model.section = .dictionary
        try draw(root, size: size, path: output + "/dictionary.png")
        let sample = ApplicationProfile(id: "test.editor", name: "Example Editor", mode: .smart,
                                        style: .trailingSpace, insertionMethod: .automatic)
        let profile = DictionaryView(preferences: .constant(Preferences(profiles: [sample])),
                                     smartReady: true, bundleID: sample.id)
            .font(.system(size: 13)).background(Theme.paper)
        try draw(profile, size: CGSize(width: 600, height: 390), path: output + "/app-profile.png")
        model.section = .overview
        try draw(root, size: size, path: output + "/overview.png")
        model.section = .history
        try draw(root, size: size, path: output + "/history.png")
        let panel = PanelView(model: model, dictation: model.dictation)
        try draw(panel, size: NSHostingView(rootView: panel).fittingSize, path: output + "/panel.png")
    }

    private func draw(_ view: some View, size: CGSize, path: String, dark: Bool = false) throws {
        let frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.frame = frame
        try savePreview(host, path: path)
    }
}

@MainActor
func savePreview(_ view: NSView, path: String) throws {
    view.layoutSubtreeIfNeeded()
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    let png = try #require(image.representation(using: .png, properties: [:]))
    try png.write(to: URL(fileURLWithPath: path))
}
