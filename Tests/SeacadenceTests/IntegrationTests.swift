import AppKit
import AVFAudio
import Combine
import Testing
@testable import Seacadence

/// Feed the same converter as the live audio sink with paced synthetic speech.
/// The editor is an offscreen NSTextView. No TCC grants or pasteboard access.
@MainActor
private final class FileInput: Recording {
    private let file: AVAudioFile
    private var stream: MicrophoneStream?

    init(url: URL) throws { file = try AVAudioFile(forReading: url) }

    func start(onSamples: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable () -> Void) throws {
        stream = try MicrophoneStream(format: file.processingFormat, onSamples: onSamples, onError: onError)
    }

    func play() async throws {
        let format = file.processingFormat
        let capacity = AVAudioFrameCount(format.sampleRate / 50)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity))
        let clock = ContinuousClock()
        let start = clock.now
        while file.framePosition < file.length {
            try file.read(into: buffer)
            try #require(buffer.frameLength > 0)
            try await clock.sleep(until: start + .seconds(Double(file.framePosition) / format.sampleRate))
            stream?.receive(frames: buffer.frameLength, data: buffer.audioBufferList)
        }
    }

    func stop() { stream?.close(flush: true); stream = nil }
    func cancel() { stream?.close(flush: false); stream = nil }
}

@Suite(.serialized)
@MainActor
struct IntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_FIXTURE"] != nil))
    func syntheticSpeechToSelection() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_FIXTURE"])
        try await exercise(path: path, smart: nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_SMART_FIXTURE"] != nil &&
                       ProcessInfo.processInfo.environment["SEACADENCE_SMART_MODEL"] != nil))
    func autoAndSmartToSelection() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_SMART_FIXTURE"])
        try await exercise(path: path, smart: localEditor())
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_EDIT_FIXTURE"] != nil &&
                       ProcessInfo.processInfo.environment["SEACADENCE_SMART_MODEL"] != nil))
    func spokenEditRequiresReview() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_EDIT_FIXTURE"])
        try await exercise(path: path, smart: localEditor(), editing: true)
    }

    private func localEditor() throws -> SmartEditor {
        let model = try #require(ProcessInfo.processInfo.environment["SEACADENCE_SMART_MODEL"])
        let helper = ProcessInfo.processInfo.environment["SEACADENCE_EDITOR"].map { URL(fileURLWithPath: $0) }
        return SmartEditor(helper: helper ?? SmartEditor.bundledHelper, weights: URL(fileURLWithPath: model))
    }

    private func exercise(path: String, smart: SmartEditor?, editing: Bool = false) async throws {
        let worker = SpeechWorker()
        let loaded = await withCheckedContinuation { result in worker.prepare { result.resume(returning: $0) } }
        try #require(loaded)
        _ = NSApplication.shared
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 100))
        let field = AXUIElementCreateApplication(getpid())
        let input = try FileInput(url: URL(fileURLWithPath: path))
        var writes = 0
        let insertion = TextInsertion(focusedTarget: {
            .init(pid: getpid(), window: field, field: field, selection: editor.selectedRange())
        }, writeSelection: { _, text in
            writes += 1
            editor.insertText(text, replacementRange: editor.selectedRange())
            return .success
        }, readSelection: { _ in
            (editor.string as NSString).substring(with: editor.selectedRange())
        })
        let dictation = Dictation(microphone: input, worker: worker, insertion: insertion)
        let source = editing ? "Встреча в пятницу в 15:00." : "replace"
        editor.string = "[\(source)]"
        editor.setSelectedRange(NSRange(location: 1, length: source.utf16.count))
        dictation.editor = smart
        var preferences = smart == nil
            ? Preferences(entries: [.init(spoken: "кофе", written: "Coffee")])
            : Preferences(language: .auto, mode: .smart)
        if smart == nil { preferences.recordingOverlay = .lastThreeWords }

        // Partial words can change as the decoder gets more context.
        var longestPreview = 0
        let observation = dictation.$recentWords.sink { words in
            guard !words.isEmpty else { return }
            #expect(dictation.phase == .listening)
            #expect(smart == nil)
            let count = words.split(whereSeparator: \.isWhitespace).count
            #expect((1...3).contains(count))
            longestPreview = max(longestPreview, count)
        }
        defer { observation.cancel() }
        dictation.start(preferences, editSelection: editing)
        try #require(dictation.phase == .listening)
        try await input.play()
        #expect(longestPreview == (smart == nil ? 3 : 0))
        #expect(writes == 0)
        #expect(editor.string == "[\(source)]")
        let clock = ContinuousClock()
        let start = clock.now
        var elapsed: Duration?
        dictation.phaseChanged = { phase in if phase == .idle { elapsed = clock.now - start } }
        dictation.release()
        #expect(dictation.recentWords.isEmpty)
        while dictation.busy && dictation.phase != .review && clock.now - start < .seconds(smart == nil ? 5 : 80) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(dictation.recentWords.isEmpty)
        if editing {
            try #require(dictation.phase == .review)
            #expect(writes == 0)
            #expect(dictation.preview == "Встреча в понедельник в 15:00.")
            dictation.replaceSelection()
            #expect(editor.string == "[Встреча в понедельник в 15:00.]")
            #expect(writes == 1)
            #expect(dictation.phase == .idle)
            return
        }
        try #require(dictation.phase == .idle)
        #expect(writes == 1)
        if smart == nil {
            #expect(editor.string == "[Привет, я буду через 10 минут. Ты уже заказал Coffee?]")
        } else {
            #expect(dictation.lastOriginal?.contains("пятницу") == true)
            #expect(!editor.string.contains("пятницу"))
            #expect(editor.string.contains("понедельник в 15:00"))
        }
        print("\(preferences.mode) to offscreen NSTextView after release: \(try #require(elapsed))")
    }
}
