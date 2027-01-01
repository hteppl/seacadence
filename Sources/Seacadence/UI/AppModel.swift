import AppKit
import AVFoundation
import Combine

enum Section: String, CaseIterable {
    case overview = "Overview"
    case history = "History"
    case dictionary = "Dictionary"
    case settings = "Settings"

    var symbol: String {
        switch self {
        case .overview: "chart.bar"
        case .history: "clock"
        case .dictionary: "book"
        case .settings: "gearshape"
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    enum ModelState { case loading, ready, failed }

    @Published var preferences: Preferences {
        didSet {
            guard oldValue != preferences else { return }
            preferences.save(to: settingsStore)
            recorder.deviceUID = preferences.microphoneUID
            if oldValue.shortcut != preferences.shortcut {
                hotKey.reset()
            }
            synchronizeShortcuts()
        }
    }
    @Published var section = Section.settings
    @Published private(set) var access = false
    @Published private(set) var microphone = AVAuthorizationStatus.notDetermined
    @Published private(set) var input = "System default"
    @Published private(set) var models = ModelState.loading
    @Published private(set) var shortcutEnabled = false
    @Published private(set) var keyCapture: ShortcutCapture?
    private var captureMonitor: Any?

    @Published private(set) var devices = [InputDevice]()
    private let recorder = Microphone()
    let smartModel = SmartModel()
    @Published private(set) var smartReady = false
    private var smartSubscription: AnyCancellable?
    let activity: ActivityStore
    let dictation: Dictation
    var openWindow: (Section) -> Void = { _ in }
    var mouseOverRecording: () -> Bool = { false }
    private let worker = SpeechWorker()
    private let hotKey = HotKey()
    private let settingsStore: UserDefaults

    init(preferences: Preferences = Preferences.load(), activity: ActivityStore = ActivityStore(),
         settingsStore: UserDefaults = .standard) {
        self.activity = activity
        self.settingsStore = settingsStore
        self.preferences = preferences
        dictation = Dictation(microphone: recorder, worker: worker)
        recorder.deviceUID = preferences.microphoneUID
        dictation.onCompletion = { [weak activity] result, seconds, application, allowHistory in
            activity?.record(text: result.text, duration: seconds, language: result.language,
                             application: application, spoken: result.raw, allowHistory: allowHistory)
        }
        smartSubscription = smartModel.$isInstalled.removeDuplicates().sink { [weak self] installed in
            guard let self else { return }
            self.smartReady = installed && FileManager.default.isExecutableFile(atPath: SmartEditor.bundledHelper.path)
            self.dictation.editor = self.smartReady ? SmartEditor(helper: SmartEditor.bundledHelper, weights: SmartModel.file) : nil
            self.synchronizeShortcuts()
        }
    }

    var hasPermissions: Bool { access && microphone == .authorized }
    var ready: Bool { hasPermissions && models == .ready && shortcutEnabled }

    var status: String {
        if models == .failed { return "Couldn’t load speech models" }
        if !hasPermissions { return "Set up dictation" }
        if models == .loading { return "Loading speech models…" }
        if !shortcutEnabled { return "Shortcut unavailable" }
        let key = preferences.shortcut
        return key.isCapsLock ? "Press Caps Lock to dictate" : "Hold \(key.title) to dictate"
    }

    func beginKeyCapture() {
        guard keyCapture == nil, !dictation.busy else { return }
        hotKey.paused = true
        keyCapture = ShortcutCapture()
        // A local monitor also lets someone choose a key before granting Accessibility.
        captureMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            let type = event.type
            let keyboard = type == .keyDown || type == .keyUp || type == .flagsChanged
            let code = keyboard ? Int64(event.keyCode) : -1
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            let repeated = type == .keyDown && event.isARepeat
            let consumed = MainActor.assumeIsolated {
                guard let self, var capture = self.keyCapture else { return false }
                switch type {
                case .keyDown, .keyUp, .flagsChanged:
                    let result = capture.receive(type, key: code, flags: flags, isRepeat: repeated)
                    switch result {
                    case .listening: self.keyCapture = capture
                    case .cancel: self.endKeyCapture()
                    case .assign(let key): self.endKeyCapture(choosing: key)
                    }
                default:
                    self.endKeyCapture()
                }
                return true
            }
            return consumed ? nil : event
        }
        if captureMonitor == nil { endKeyCapture() }
    }

    func endKeyCapture(choosing key: Shortcut? = nil) {
        guard keyCapture != nil || key != nil else { return }
        if let captureMonitor { NSEvent.removeMonitor(captureMonitor) }
        captureMonitor = nil
        keyCapture = nil
        if let key, !dictation.busy { preferences.shortcut = key }
        hotKey.paused = false
    }

    func frontApplicationChanged(to pid: pid_t) {
        hotKey.frontApplicationChanged()
        dictation.frontApplicationChanged(to: pid)
    }

    private func synchronizeShortcuts() {
        hotKey.shortcut = preferences.shortcut
        hotKey.handsFreeEnabled = preferences.handsFreeEnabled
        hotKey.reinsertEnabled = preferences.reinsertEnabled
        hotKey.editEnabled = smartReady && preferences.voiceEditsEnabled
        hotKey.reinsertShortcut = preferences.reinsertShortcut
    }

    func launch() {
        synchronizeShortcuts()
        hotKey.active = { [weak self] in self?.dictation.busy == true }
        hotKey.externalInput = { [weak self] mouse in
            guard let self, !mouse || !self.mouseOverRecording() else { return }
            self.dictation.externalInput()
        }
        hotKey.handle = { [weak self] action in
            guard let self else { return }
            switch action {
            case .start, .startLocked, .editSelection:
                guard ready else { return }
                let app = NSWorkspace.shared.frontmostApplication
                var resolved = preferences.resolved(for: app?.bundleIdentifier)
                if resolved.mode == .smart && !smartReady { resolved.mode = .clean }
                dictation.start(resolved, application: app?.localizedName, editSelection: action == .editSelection,
                                allowHistory: activity.historyEnabled)
                if action == .startLocked { dictation.enableHandsFree() }
            case .handsFree: dictation.enableHandsFree()
            case .reinsert: dictation.reinsert(preferences)
            case .release: dictation.release()
            case .cancel: dictation.cancel()
            }
        }
        Task { await smartModel.verify() }
        prepare()
        refresh()
    }

    func prepare() {
        models = .loading
        worker.prepare { [weak self] success in
            Task { @MainActor in
                guard let self else { return }
                let packs = await LanguagePacks.shared.installed()
                self.preferences.reconcileLanguages(with: packs)
                self.models = success ? .ready : .failed
                self.refresh()
            }
        }
    }

    func refresh() {
        let trusted = AXIsProcessTrusted()
        if access != trusted { access = trusted }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if microphone != status { microphone = status }
        let name = status == .authorized ? AVCaptureDevice.default(for: .audio)?.localizedName : nil
        let available = status == .authorized ? InputDevice.available() : []
        if devices != available { devices = available }
        let inputName = preferences.microphoneUID.map { uid in
            available.first { $0.id == uid }?.name ?? "Input unavailable"
        } ?? name ?? "System default"
        if input != inputName { input = inputName }
        if hasPermissions, models == .ready {
            let enabled = hotKey.install()
            if enabled != shortcutEnabled { shortcutEnabled = enabled }
        } else if hotKey.installed {
            hotKey.uninstall()
            shortcutEnabled = false
        }
    }

    func requestMicrophone() {
        guard microphone == .notDetermined else {
            openPrivacy("Microphone")
            return
        }
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            // A bare SwiftPM executable has no usage description. Only the app can prompt.
            openPrivacy("Microphone")
            return
        }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            DispatchQueue.main.async { self?.refresh() }
        }
    }

    func requestAccess() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        if !AXIsProcessTrustedWithOptions(options) { openPrivacy("Accessibility") }
        refresh()
    }

    private func openPrivacy(_ service: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(service)") {
            NSWorkspace.shared.open(url)
        }
    }

    func suspend() {
        endKeyCapture()
        hotKey.reset()
    }

    func shutDown() {
        endKeyCapture()
        smartModel.cancel()
        hotKey.uninstall()
        dictation.shutDown()
    }
}
