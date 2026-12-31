import Foundation
import Combine

@MainActor
protocol Recording: AnyObject {
    func start(onSamples: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable () -> Void) throws
    func stop()
    func cancel()
}

extension Microphone: Recording {}

enum RecognitionUpdate: Sendable {
    case level(Double)
    case recentWords(String)
}

protocol Recognizing: Sendable {
    func begin(_ id: UUID, preferences: Preferences, update: @escaping @MainActor @Sendable (RecognitionUpdate) -> Void,
               completion: @escaping @MainActor @Sendable (RecognitionResult?) -> Void)
    func push(_ audio: [Float], id: UUID)
    func finish(_ id: UUID)
    func cancel(_ id: UUID)
}

/// All mutable state, including the native pointers, is confined to this FIFO.
/// Enqueuing directly from the converter preserves ordering through stop and finish.
final class SpeechWorker: Recognizing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "Seacadence.recognition", qos: .userInitiated)
    private var models: SpeechModels?
    private var current: UUID?
    private var session: SpeechSession?
    private var preferences = Preferences()
    private var report: (@MainActor @Sendable (RecognitionUpdate) -> Void)?
    private var completion: (@MainActor @Sendable (RecognitionResult?) -> Void)?
    private var frames = 0

    func prepare(_ ready: @escaping @MainActor @Sendable (Bool) -> Void) {
        queue.async { [self] in
            if models == nil { models = try? SpeechModels() }
            let success = models != nil
            DispatchQueue.main.async { ready(success) }
        }
    }

    func begin(_ id: UUID, preferences: Preferences, update: @escaping @MainActor @Sendable (RecognitionUpdate) -> Void,
               completion: @escaping @MainActor @Sendable (RecognitionResult?) -> Void) {
        queue.async { [self] in
            current = id
            self.preferences = preferences
            report = preferences.recordingOverlay == .hidden ? nil : update
            self.completion = completion
            frames = 0
            guard let models else { return complete(nil) }
            do {
                session = try SpeechSession(models: models, language: preferences.language,
                                            hints: preferences.hints, preferredLanguage: preferences.preferredLanguage,
                                            autoLanguages: preferences.autoLanguages,
                                            previewWordLimit: preferences.recordingOverlay.wordLimit)
            } catch { complete(nil) }
        }
    }

    func push(_ audio: [Float], id: UUID) {
        queue.async { [self] in
            guard current == id, let session, !audio.isEmpty else { return }
            if let report {
                frames += audio.count
                if frames >= 640 {
                    frames = 0
                    let power = audio.reduce(0.0) { $0 + Double($1 * $1) } / Double(audio.count)
                    let level = min(1, sqrt(power) * 9)
                    DispatchQueue.main.async { report(.level(level)) }
                }
            }
            let previous = session.transcript.recentWords
            do { try session.push(audio) } catch { return complete(nil) }
            let words = session.transcript.recentWords
            if let report, words != previous {
                DispatchQueue.main.async { report(.recentWords(words)) }
            }
        }
    }

    func finish(_ id: UUID) {
        queue.async { [self] in
            guard current == id, let session else { return }
            do {
                let text = try session.finish()
                complete(preferences.formatted(text, language: session.selectedLanguage ?? preferences.preferredLanguage))
            } catch { complete(nil) }
        }
    }

    func cancel(_ id: UUID) {
        queue.async { [self] in
            if current == id { reset() }
        }
    }

    private func complete(_ text: RecognitionResult?) {
        let deliver = completion
        reset()
        DispatchQueue.main.async { deliver?(text) }
    }

    private func reset() {
        current = nil
        session = nil
        completion = nil
        report = nil
        preferences = Preferences()
    }
}

@MainActor
final class Dictation: ObservableObject {
    enum Phase: Equatable {
        case idle, listening, processing, editing, review, needsCopy, error(String)
    }

    @Published private(set) var phase: Phase = .idle {
        didSet { phaseChanged(phase) }
    }
    @Published private(set) var level = 0.0
    @Published private(set) var recentWords = ""
    var recordingOverlay: RecordingOverlay { preferences.recordingOverlay }
    @Published private(set) var lastText: String?
    @Published private(set) var handsFree = false
    @Published private(set) var lastOriginal: String?
    @Published private(set) var preview: String?
    var editingSelection: Bool { selection != nil }
    var editor: (any TextEditing)?
    var onCompletion: (RecognitionResult, TimeInterval, String?, Bool) -> Void = { _, _, _, _ in }
    private var preferences = Preferences()
    private var selection: String?
    private var allowHistory = false
    private var editingTask: Task<Void, Never>?
    private var started = 0.0
    private var spokenDuration = 0.0
    private var application: String?
    var phaseChanged: (Phase) -> Void = { _ in }
    private var current: UUID?
    @Published private var target: TextInsertion.Target?
    private var latestDelivery: UUID?
    private let microphone: any Recording
    private let worker: any Recognizing
    private let insertion: TextInsertion

    init(microphone: any Recording = Microphone(), worker: any Recognizing, insertion: TextInsertion = TextInsertion()) {
        self.microphone = microphone
        self.worker = worker
        self.insertion = insertion
    }

    var busy: Bool { current != nil || phase == .review }

    func start(_ preferences: Preferences, application: String? = nil, editSelection: Bool = false,
               allowHistory: Bool = false) {
        guard !busy else { return }
        latestDelivery = nil
        var preferences = preferences
        target = insertion.capture()
        if editSelection {
            guard editor != nil, let source = insertion.selectedText(in: target) else {
                target = nil
                phase = .error("Select editable text first (1–4,000)")
                return
            }
            selection = source
            preferences.mode = .raw
        }
        self.preferences = preferences
        self.allowHistory = allowHistory
        let id = UUID()
        current = id
        handsFree = false
        self.application = application
        insertion.watch(target) { [weak self] in
            guard let self, self.current == id else { return }
            self.target = nil
        }
        level = 0
        worker.begin(id, preferences: preferences) { [weak self] update in
            guard let self, self.current == id, self.phase == .listening else { return }
            switch update {
            case .level(let value): self.level = value
            case .recentWords(let words):
                if self.recordingOverlay.wordLimit > 0 { self.recentWords = words }
            }
        } completion: { [weak self] text in
            self?.complete(id, text: text)
        }

        do {
            try microphone.start { [worker] audio in
                worker.push(audio, id: id)
            } onError: { [weak self] in
                DispatchQueue.main.async { self?.inputFailed(id) }
            }
            started = ProcessInfo.processInfo.systemUptime
            phase = .listening
        } catch { inputFailed(id) }
    }

    func enableHandsFree() {
        guard phase == .listening else { return }
        handsFree = true
        phaseChanged(phase)
    }

    func reinsert(_ preferences: Preferences = Preferences()) {
        guard !busy else { return }
        guard let lastText else {
            phase = .error("No dictation to insert")
            return
        }
        let destination = insertion.capture()
        let method = preferences.resolved(for: destination?.bundleIdentifier).insertionMethod
        phase = insert(lastText, into: destination, method: method) ? .idle : .needsCopy
    }

    func copy(_ text: String) { insertion.copy(text) }

    func release() {
        guard phase == .listening, let id = current else { return }
        spokenDuration = ProcessInfo.processInfo.systemUptime - started
        handsFree = false
        recentWords = ""
        phase = .processing
        microphone.stop()
        worker.finish(id)
    }

    func frontApplicationChanged(to pid: pid_t) {
        // Returning to the original app must not revive an abandoned selection.
        if target?.pid != pid { target = nil }
    }

    func cancel() {
        latestDelivery = nil
        if let id = current {
            current = nil
            microphone.cancel()
            worker.cancel(id)
        }
        editingTask?.cancel()
        reset()
        phase = .idle
    }

    private func reset() {
        insertion.stopWatching()
        current = nil
        editingTask = nil
        target = nil
        preview = nil
        recentWords = ""
        selection = nil
        preferences = Preferences()
        handsFree = false
    }

    private func inputFailed(_ id: UUID) {
        guard current == id, phase != .editing, phase != .review else { return }
        cancel()
        phase = .error("Check your microphone")
    }

    private func complete(_ id: UUID, text result: RecognitionResult?) {
        guard current == id, phase == .listening || phase == .processing else { return }
        guard let result, phase == .processing else {
            cancel()
            phase = .error("Recognition failed")
            return
        }
        guard !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            reset()
            phase = .idle
            return
        }
        guard editingSelection || (preferences.mode == .smart && !result.expanded) else {
            deliver(result.text, result: result)
            return
        }
        let request = EditRequest(text: result.text, language: result.language, selection: selection,
                                  layout: preferences.smartLayout, style: preferences.style,
                                  protectedTerms: preferences.entries.map(\.written))
        phase = .editing
        editingTask = Task { [weak self, editor] in
            let edited = try? await editor?.edit(request)
            guard !Task.isCancelled, let self, self.current == id else { return }
            self.editingTask = nil
            if self.editingSelection {
                guard let edited else {
                    self.reset()
                    self.phase = .error("Couldn’t edit the selection")
                    return
                }
                self.preview = edited
                self.phase = .review
            } else {
                self.deliver(edited ?? result.raw, result: result, fallback: edited == nil)
            }
        }
    }

    private func deliver(_ text: String, result: RecognitionResult, fallback: Bool = false) {
        let destination = target
        lastOriginal = preferences.mode == .smart && text != result.raw ? result.raw : nil
        lastText = text
        let method = preferences.insertionMethod
        reset()
        if insert(text, into: destination, method: method) {
            phase = fallback ? .error("Smart failed · Original inserted") : .idle
        } else {
            phase = .needsCopy
        }
        let completed = RecognitionResult(raw: result.raw, text: text, language: result.language, expanded: result.expanded)
        onCompletion(completed, spokenDuration, application, allowHistory)
    }

    private func insert(_ text: String, into destination: TextInsertion.Target?, method: InsertionMethod,
                        isEdit: Bool = false) -> Bool {
        let id = UUID()
        latestDelivery = id
        return insertion.insert(text, into: destination, method: method) { [weak self] in
            // No reader asked for this paste. Offer recovery only for the latest
            // action, without retrying or saving a voice edit in dictation history.
            guard let self, self.latestDelivery == id, !self.busy else { return }
            if isEdit {
                self.preview = text
                self.phase = .review
            } else {
                self.phase = .needsCopy
            }
        }
    }

    // Never log a selection or its instruction as dictation history. The target may have
    // changed while the model was running, even if its UTF-16 range is still identical.
    func replaceSelection() {
        guard phase == .review, let preview, let selection else { return }
        guard insertion.selectedText(in: target) == selection,
              insert(preview, into: target, method: preferences.insertionMethod, isEdit: true) else {
            target = nil
            phaseChanged(.review)
            return
        }
        reset()
        phase = .idle
    }

    var canReplace: Bool { phase == .review && target != nil }

    func copyPreview() {
        guard phase == .review, let preview else { return }
        insertion.copy(preview)
        reset()
        phase = .idle
    }

    func copyLast() {
        guard let lastText else { return }
        insertion.copy(lastText)
        if phase == .needsCopy { phase = .idle }
    }

    func shutDown() {
        cancel()
        insertion.restoreClipboardIfNeeded()
    }
}
