import AppKit
import AVFAudio
import Combine
import Darwin
import Testing
@testable import Seacadence

/// Feed the same converter as the live audio sink with paced synthetic speech.
/// Only offscreen editors and isolated test pasteboards. No TCC grants.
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

    func pause() async throws {
        let format = file.processingFormat
        let frames = AVAudioFrameCount(format.sampleRate / 50)
        let silence = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        silence.frameLength = frames
        for channel in UnsafeMutableAudioBufferListPointer(silence.mutableAudioBufferList) {
            memset(channel.mData, 0, Int(channel.mDataByteSize))
        }
        for _ in 0..<70 {
            try await Task.sleep(for: .milliseconds(20))
            stream?.receive(frames: frames, data: silence.audioBufferList)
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_FIXTURE"] != nil))
    func speechToJetBrainsPromptWhileHolding() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_FIXTURE"])
        try await exerciseJetBrains(path: path, smart: nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_FIXTURE"] != nil))
    func rawSpeechCompletesWhenJetBrainsCannotReadBackTheDraft() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_FIXTURE"])
        try await exerciseJetBrains(path: path, smart: nil, readable: false)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_SMART_FIXTURE"] != nil &&
                       ProcessInfo.processInfo.environment["SEACADENCE_SMART_MODEL"] != nil))
    func smartRevisesLiveJetBrainsPrompt() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_SMART_FIXTURE"])
        try await exerciseJetBrains(path: path, smart: localEditor())
    }

    private func exerciseJetBrains(path: String, smart: SmartEditor?, readable: Bool = true) async throws {
        let input = try FileInput(url: URL(fileURLWithPath: path))
        let worker = SpeechWorker()
        let loaded = await withCheckedContinuation { result in worker.prepare { result.resume(returning: $0) } }
        try #require(loaded)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setString("Before", forType: .string))
        let field = AXUIElementCreateApplication(getpid())
        let tty = try PromptPTY()
        let prompt = ">>> "
        var line = prompt
        var first: String?
        var pastes = 0
        let clock = ContinuousClock()
        var started = clock.now
        let insertion = TextInsertion(pasteboard: board, focusedTarget: {
            .init(pid: getpid(), window: field, field: field, selection: NSRange(location: line.utf16.count, length: 0),
                  bundleIdentifier: "com.jetbrains.pycharm", role: kAXTextAreaRole)
        }, writeSelection: { _, _ in Issue.record("AX wrote to the screen"); return .failure },
        sendPaste: { _ in
            guard let text = board.string(forType: .string) else { return false }
            if first == nil {
                first = text
                print("First JetBrains test fragment after \(clock.now - started)")
            }
            pastes += 1
            guard tty.paste(text) else { return false }
            line += text
            return true
        }, rangeAccess: .init(canEdit: { _ in false }, read: { _, range in
            guard readable, range.location >= prompt.utf16.count, NSMaxRange(range) <= line.utf16.count else { return nil }
            return (line as NSString).substring(with: range)
        }, select: { _, _ in Issue.record("AX changed the screen selection"); return .failure }),
        sendBackspace: { _ in
            guard readable, line.count > prompt.count else { Issue.record("Unverified deletion"); return false }
            guard tty.erase() else { return false }
            line.removeLast()
            return true
        })
        let dictation = Dictation(microphone: input, worker: worker, insertion: insertion)
        defer { dictation.shutDown() }
        dictation.editor = smart
        let mode: FormattingMode = smart == nil ? (readable ? .clean : .raw) : .smart
        dictation.start(Preferences(language: .ru, mode: mode,
                                    insertionTiming: .live, recordingOverlay: .lastFiveWords))
        try #require(dictation.phase == .listening)
        started = clock.now
        try await input.play()
        #expect(dictation.phase == .listening)
        #expect(first?.isEmpty == false)
        #expect(line.hasPrefix(prompt))
        #expect(line.count > prompt.count)
        if smart == nil {
            #expect(first == "Привет")
            #expect(pastes >= 3)
            #expect(line.hasPrefix(prompt + "Привет, я буду"))
        } else {
            let pause = clock.now
            try await input.pause()
            // The synthetic voice can be heard as either Перенеси or Перенесите.
            let corrected = "встречу на понедельник в 15:00"
            while !line.hasSuffix(corrected) && clock.now - pause < .seconds(12) {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(line.hasPrefix(prompt + "Перенес"))
            #expect(line.hasSuffix(corrected) && !line.contains("пятницу"))
            #expect(dictation.phase == .listening && dictation.lastText == nil)
            print("Smart preview after \(clock.now - pause) of silence")
        }
        dictation.release()
        let deadline = clock.now + .seconds(smart == nil ? 5 : 80)
        while dictation.busy, clock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(dictation.phase == .idle)
        let final = try #require(dictation.lastText)
        #expect(line == prompt + final)
        let fromTTY = try tty.capturedInput()
        print("PTY \(mode) used \(pastes) pastes and \(tty.erased) deletions")
        #expect(fromTTY.elementsEqual(final.utf8))
        if !readable {
            #expect(final == "Привет, я буду через десять минут. Ты уже заказал кофе?")
        } else if smart == nil {
            #expect(final == "Привет, я буду через 10 минут. Ты уже заказал кофе?")
        } else {
            expectRescheduledMeeting(final, original: dictation.lastOriginal)
            #expect(final.components(separatedBy: "понедельник").count == 2)
        }
        #expect(board.string(forType: .string) == "Before")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_FIXTURE"] != nil),
          arguments: [InsertionTiming.live, .threeWords])
    func speechUpdatesFieldBeforeRelease(_ timing: InsertionTiming) async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_FIXTURE"])
        let input = try FileInput(url: URL(fileURLWithPath: path))
        let worker = SpeechWorker()
        let loaded = await withCheckedContinuation { result in worker.prepare { result.resume(returning: $0) } }
        try #require(loaded)
        _ = NSApplication.shared
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 100))
        view.isRichText = false
        view.string = "[]"
        view.setAccessibilitySelectedTextRange(NSRange(location: 1, length: 0))
        let field = AXUIElementCreateApplication(getpid())
        var counts: [Int] = []
        let insertion = TextInsertion(focusedTarget: {
            .init(pid: getpid(), window: field, field: field, selection: view.accessibilitySelectedTextRange(),
                  role: kAXTextAreaRole)
        }, writeSelection: { _, text in
            view.setAccessibilitySelectedText(text)
            counts.append(view.string.dropFirst().dropLast().split(whereSeparator: \.isWhitespace).count)
            return .success
        }, readSelection: { _ in view.accessibilitySelectedText() }, focusEvents: { _, _ in view }, rangeAccess: .init(
            canEdit: { _ in true },
            read: { _, range in view.accessibilityString(for: range) },
            select: { _, range in view.setAccessibilitySelectedTextRange(range); return .success }
        ))
        let dictation = Dictation(microphone: input, worker: worker, insertion: insertion)
        defer { dictation.cancel() }
        dictation.start(Preferences(entries: [.init(spoken: "кофе", written: "Coffee")],
                                    insertionTiming: timing, recordingOverlay: .hidden))
        try #require(dictation.phase == .listening)
        try await input.play()
        let draftDeadline = ContinuousClock.now + .seconds(5)
        while view.string == "[]" && dictation.phase == .listening && ContinuousClock.now < draftDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(dictation.phase == .listening)
        #expect(Set(counts.filter { $0 > 0 }).count >= 2)
        if timing == .threeWords { #expect(counts.allSatisfy { $0.isMultiple(of: 3) }) }
        dictation.release()
        let deadline = ContinuousClock.now + .seconds(5)
        while dictation.busy && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(dictation.phase == .idle)
        #expect(view.string == "[Привет, я буду через 10 минут. Ты уже заказал Coffee?]")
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

    private func expectRescheduledMeeting(_ text: String, original: String?) {
        #expect(original?.contains("пятницу") == true)
        #expect(!text.contains("пятницу"))
        #expect(text.contains("понедельник в 15:00"))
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
            expectRescheduledMeeting(editor.string, original: dictation.lastOriginal)
        }
        print("\(preferences.mode) to offscreen NSTextView after release: \(try #require(elapsed))")
    }
}

// No shell, subprocess or foreground window is attached to either end.
private final class PromptPTY {
    private var master: Int32 = -1
    private var slave: Int32 = -1
    private(set) var erased = 0

    init() throws {
        try #require(openpty(&master, &slave, nil, nil, nil) == 0)
        var settings = termios()
        try #require(tcgetattr(slave, &settings) == 0)
        settings.c_lflag = tcflag_t(ICANON)
        settings.c_iflag = tcflag_t(IUTF8)
        settings.c_cc.0 = 4 // VEOF
        settings.c_cc.3 = 127 // VERASE
        try #require(tcsetattr(slave, TCSANOW, &settings) == 0)
    }

    deinit {
        if master >= 0 { close(master) }
        if slave >= 0 { close(slave) }
    }

    func paste(_ text: String) -> Bool {
        guard !text.contains(where: { $0.isNewline }) else { return false }
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBytes { write(master, $0.baseAddress, $0.count) == $0.count }
    }

    func erase() -> Bool {
        erased += 1
        var byte: UInt8 = 127
        return write(master, &byte, 1) == 1
    }

    func capturedInput() throws -> ArraySlice<UInt8> {
        // Flush the canonical input buffer with EOF without submitting a line.
        var eof: UInt8 = 4
        try #require(write(master, &eof, 1) == 1)
        var p = pollfd(fd: slave, events: Int16(POLLIN), revents: 0)
        try #require(poll(&p, 1, 1500) > 0)
        var bytes = [UInt8](repeating: 0, count: 2048)
        let count = read(slave, &bytes, bytes.count)
        try #require(count > 0)
        return bytes.prefix(count)
    }
}
