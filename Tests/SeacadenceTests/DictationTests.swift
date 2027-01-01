import AppKit
import Testing
import os
@testable import Seacadence

@MainActor
final class FakeRecording: Recording {
    enum Failure: Error { case unavailable }

    var failsOnStart = false
    var samples: (@Sendable ([Float]) -> Void)?
    var fail: (@Sendable () -> Void)?
    var tail: [Float] = []
    var starts = 0
    var stops = 0
    var cancellations = 0

    func start(onSamples: @escaping @Sendable ([Float]) -> Void, onError: @escaping @Sendable () -> Void) throws {
        starts += 1
        if failsOnStart { throw Failure.unavailable }
        samples = onSamples
        fail = onError
    }

    func stop() {
        stops += 1
        if !tail.isEmpty { samples?(tail) }
    }

    func cancel() { cancellations += 1 }
}

final class FakeRecognizer: Recognizing {
    struct Session: Sendable {
        let id: UUID
        let preferences: Preferences
        let update: @MainActor @Sendable (RecognitionUpdate) -> Void
        let complete: @MainActor @Sendable (String?) -> Void
    }

    enum Event: Equatable, Sendable {
        case begin(UUID), push(UUID, [Float]), finish(UUID), cancel(UUID)
    }

    private let state = OSAllocatedUnfairLock(initialState: (session: Session?.none, events: [Event]()))
    var session: Session? { state.withLock { $0.session } }
    var events: [Event] { state.withLock { $0.events } }

    func begin(_ id: UUID, preferences: Preferences, update: @escaping @MainActor @Sendable (RecognitionUpdate) -> Void,
               completion: @escaping @MainActor @Sendable (RecognitionResult?) -> Void) {
        state.withLock {
            $0.session = Session(id: id, preferences: preferences, update: { event in
                if case .draft(let text, let language, let committed) = event {
                    var formatter = DraftFormatter(preferences)
                    update(formatter.update(text, language: language, committed: committed))
                } else {
                    update(event)
                }
            }, complete: { text in
                completion(text.map { preferences.formatted($0, language: preferences.language) })
            })
            $0.events.append(.begin(id))
        }
    }

    func push(_ audio: [Float], id: UUID) { state.withLock { $0.events.append(.push(id, audio)) } }
    func finish(_ id: UUID) { state.withLock { $0.events.append(.finish(id)) } }
    func cancel(_ id: UUID) { state.withLock { $0.events.append(.cancel(id)) } }
}

@MainActor
struct DictationTests {
    @MainActor
    private final class Editor {
        var focus: TextInsertion.Target? = .init(
            pid: 101, window: AXUIElementCreateApplication(102),
            field: AXUIElementCreateApplication(103), selection: nil
        )
        var selected: String?
        var writes: [String] = []
    }

    private let microphone = FakeRecording()
    private let worker = FakeRecognizer()
    private let editor = Editor()
    private let board = NSPasteboard.withUniqueName()
    private let dictation: Dictation

    init() {
        let insertion = TextInsertion(
            pasteboard: board,
            focusedTarget: { [editor] in editor.focus },
            writeSelection: { [editor] _, text in
                editor.writes.append(text)
                return .success
            },
            sendPaste: { _ in
                Issue.record("Unexpected paste")
                return false
            },
            readSelection: { [editor] _ in editor.selected }
        )
        dictation = Dictation(microphone: microphone, worker: worker, insertion: insertion)
    }

    private func start(_ preferences: Preferences = Preferences()) throws -> FakeRecognizer.Session {
        dictation.start(preferences)
        return try #require(worker.session)
    }

    // Microphone errors are dispatched to the main queue. Wait behind them without a timer.
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func oneHoldFlushesTailAndInsertsOnce() throws {
        defer { board.releaseGlobally() }
        var phases: [Dictation.Phase] = []
        dictation.phaseChanged = { phases.append($0) }
        let preferences = Preferences(language: .uk, mode: .raw)
        let session = try start(preferences)
        dictation.start(Preferences())
        #expect(session.preferences == preferences)
        #expect(microphone.starts == 1)
        #expect(dictation.busy)
        session.update(.level(0.7))
        microphone.samples?([0.3])
        microphone.tail = [0.2]
        dictation.release()
        dictation.release()
        dictation.start(Preferences())
        session.update(.level(0.1))
        #expect(dictation.level == 0.7)
        #expect(microphone.stops == 1)
        #expect(worker.events == [
            .begin(session.id), .push(session.id, [0.3]), .push(session.id, [0.2]), .finish(session.id)
        ])
        #expect(editor.writes.isEmpty)
        session.complete("Привіт!")
        session.complete("Дубль")
        #expect(phases == [.listening, .processing, .idle])
        #expect(!dictation.busy)
        #expect(editor.writes == ["Привіт!"])
        #expect(dictation.lastText == "Привіт!")
    }

    @Test(arguments: RecordingOverlay.allCases)
    func onlyLiveWordOverlaysReceiveDrafts(_ mode: RecordingOverlay) throws {
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let session = try start(Preferences(recordingOverlay: mode))
        #expect(dictation.recordingOverlay == mode)
        dictation.enableHandsFree()
        session.update(.recentWords("Проверь код"))
        #expect(dictation.recentWords == (mode.wordLimit > 0 ? "Проверь код" : ""))
        #expect(dictation.preview == nil)
        #expect(dictation.lastText == nil)
        #expect(editor.writes.isEmpty)
        #expect(board.changeCount == before)
        dictation.release()
        #expect(dictation.recentWords.isEmpty)
        #expect(dictation.recordingOverlay == mode)
        session.update(.recentWords("Опоздало"))
        #expect(dictation.recentWords.isEmpty)
        session.complete("Проверь код перед отправкой.")
        #expect(editor.writes == ["Проверь код перед отправкой."])
        #expect(dictation.recentWords.isEmpty)
    }

    @Test func cancellingClearsWordsAndRejectsLateDrafts() throws {
        defer { board.releaseGlobally() }
        let settings = Preferences(recordingOverlay: .lastFiveWords)
        let first = try start(settings)
        first.update(.recentWords("First draft"))
        dictation.cancel()
        #expect(dictation.recentWords.isEmpty)
        let second = try start(settings)
        second.update(.recentWords("New draft"))
        first.update(.recentWords("Late draft"))
        #expect(dictation.recentWords == "New draft")
        second.complete(nil)
        #expect(dictation.recentWords.isEmpty)
        #expect(editor.writes.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_PREVIEWS"] != nil))
    func renderRecordingOverlays() throws {
        defer { board.releaseGlobally() }
        _ = NSApplication.shared
        let output = try #require(ProcessInfo.processInfo.environment["SEACADENCE_PREVIEWS"])
        let panel = Overlay().makePanel(dictation)
        let content = try #require(panel.contentView)
        for mode in [RecordingOverlay.lastThreeWords, .lastFiveWords, .lastEightWords] {
            let session = try start(Preferences(recordingOverlay: mode))
            let size = try #require(Overlay.size(for: dictation.phase, mode: mode))
            panel.setContentSize(size)
            panel.appearance = NSAppearance(named: mode == .lastFiveWords ? .darkAqua : .aqua)
            if mode == .lastEightWords { dictation.enableHandsFree() }
            content.layoutSubtreeIfNeeded()
            for value in [0.05, 0.35, 1, 0.22, 0.1] { session.update(.level(value)) }
            let words = "Давай перенесём встречу на понедельник в три часа".split(separator: " ")
            session.update(.recentWords(words.suffix(mode.wordLimit).joined(separator: " ")))
            try savePreview(content, path: output + "/overlay-\(mode.wordLimit).png")
            dictation.cancel()
        }
    }

    @Test func silencePreservesLastResult() throws {
        defer { board.releaseGlobally() }
        let before = board.changeCount
        for text in ["Первая фраза", "", "  \t\n"] {
            let session = try start()
            dictation.release()
            session.complete(text)
            #expect(dictation.phase == .idle)
            #expect(!dictation.busy)
        }
        #expect(dictation.lastText == "Первая фраза")
        #expect(editor.writes == ["Первая фраза"])
        #expect(board.changeCount == before)
    }

    @Test(arguments: [false, true])
    func cancellingDiscardsLateEventsAcrossSessions(afterRelease: Bool) async throws {
        defer { board.releaseGlobally() }
        let old = try start()
        let oldError = try #require(microphone.fail)
        if afterRelease { dictation.release() }
        dictation.cancel()
        dictation.release()
        #expect(!dictation.busy)
        #expect(dictation.phase == .idle)
        #expect(worker.events.last == .cancel(old.id))
        #expect(microphone.cancellations == 1)
        old.complete("Отменено")
        let current = try start()
        #expect(current.id != old.id)
        oldError()
        await drainMainQueue()
        old.update(.level(1))
        old.complete(nil)
        #expect(dictation.phase == .listening)
        #expect(dictation.level == 0)
        dictation.release()
        old.complete("Опоздало")
        #expect(dictation.phase == .processing)
        #expect(dictation.lastText == nil)
        current.complete("Новая фраза")
        #expect(editor.writes == ["Новая фраза"])
        #expect(dictation.lastText == "Новая фраза")
    }

    @Test(arguments: [false, true])
    func microphoneFailureCancelsRecognition(onStart: Bool) async throws {
        defer { board.releaseGlobally() }
        microphone.failsOnStart = onStart
        let session = try start()
        if !onStart {
            let fail = try #require(microphone.fail)
            fail()
            await drainMainQueue()
        }
        dictation.release()
        session.complete("Поздний результат")
        #expect(worker.events == [.begin(session.id), .cancel(session.id)])
        #expect(microphone.cancellations == 1)
        #expect(!dictation.busy)
        #expect(editor.writes.isEmpty)
        #expect(dictation.lastText == nil)
        if case .error = dictation.phase { return }
        Issue.record("Expected microphone error")
    }

    @Test(arguments: [false, true])
    func recognitionFailureStopsSession(afterRelease: Bool) throws {
        defer { board.releaseGlobally() }
        let session = try start()
        if afterRelease { dictation.release() }
        session.complete(nil)
        session.complete("Дубль")
        #expect(!dictation.busy)
        #expect(editor.writes.isEmpty)
        #expect(worker.events.last == .cancel(session.id))
        if case .error = dictation.phase { return }
        Issue.record("Expected recognition error")
    }

    @Test func switchingAwayAndBackDoesNotReviveTheTarget() throws {
        defer { board.releaseGlobally() }
        let session = try start()
        dictation.frontApplicationChanged(to: 404)
        dictation.frontApplicationChanged(to: 101)
        dictation.release()
        session.complete("Для копирования")
        #expect(editor.writes.isEmpty)
        #expect(dictation.phase == .needsCopy)
    }

    @Test(arguments: [false, true])
    func missingOrLostFocusRequiresExplicitCopy(missingAtStart: Bool) throws {
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let initial = editor.focus
        if missingAtStart { editor.focus = nil }
        let session = try start()
        dictation.release()
        editor.focus = missingAtStart ? initial : nil
        session.complete("Для копирования")
        #expect(!dictation.busy)
        #expect(dictation.phase == .needsCopy)
        #expect(board.changeCount == before)
        #expect(editor.writes.isEmpty)
        dictation.copyLast()
        #expect(board.string(forType: .string) == "Для копирования")
        #expect(dictation.phase == .idle)
    }

    @Test func handsFreeAndReinsertCountOnlyOnce() throws {
        defer { board.releaseGlobally() }
        var records = 0
        dictation.onCompletion = { result, _, _, _ in
            #expect(result.text == "Фраза")
            records += 1
        }
        let session = try start()
        dictation.enableHandsFree()
        #expect(dictation.handsFree)
        dictation.reinsert()
        #expect(editor.writes.isEmpty)
        dictation.release()
        session.complete("Фраза")
        #expect(!dictation.handsFree)
        dictation.reinsert()
        #expect(editor.writes == ["Фраза", "Фраза"])
        #expect(records == 1)
    }

    @Test func dictationSnapshotsMethodAndReinsertUsesNewProfile() throws {
        defer { board.releaseGlobally() }
        var actions: [String] = []
        let insertion = TextInsertion(
            pasteboard: board, focusedTarget: { [editor] in editor.focus },
            writeSelection: { _, text in actions.append("direct " + text); return .success },
            sendPaste: { _ in Issue.record("Unexpected paste"); return false },
            sendTyping: { text, _ in actions.append("typing " + text); return true }
        )
        let session = Dictation(microphone: microphone, worker: worker, insertion: insertion)
        var preferences = Preferences(mode: .raw, insertionMethod: .typing)
        session.start(preferences)
        preferences.insertionMethod = .direct
        session.release()
        try #require(worker.session).complete("Готово")
        session.reinsert(preferences)
        editor.focus?.bundleIdentifier = "test.editor"
        preferences.profiles = [.init(id: "test.editor", name: "Editor", insertionMethod: .typing)]
        session.reinsert(preferences)
        #expect(actions == ["typing Готово", "direct Готово", "typing Готово"])
    }

    @Test(arguments: ["unread", "new-session", "edit"])
    func unreadPasteOffersRecoveryWithoutRetry(scenario: String) async throws {
        defer { board.releaseGlobally() }
        try #require(board.setString("Before", forType: .string))
        let edit = scenario == "edit"
        var pastes = 0
        editor.focus = .init(pid: 101, window: AXUIElementCreateApplication(102),
                             field: AXUIElementCreateApplication(103), selection: NSRange(location: 1, length: 5))
        let insertion = TextInsertion(
            pasteboard: board, focusedTarget: { [editor] in editor.focus },
            writeSelection: { _, _ in Issue.record("Unexpected AX write"); return .failure },
            sendPaste: { _ in pastes += 1; return true }, readSelection: { _ in "Hello" }
        )
        let session = Dictation(microphone: microphone, worker: worker, insertion: insertion)
        session.editor = StubEditor(answer: "Привет")
        session.start(Preferences(insertionMethod: .paste), editSelection: edit)
        session.release()
        try #require(worker.session).complete("Текст")
        if edit {
            for _ in 0..<100 where session.phase == .editing { try await Task.sleep(for: .milliseconds(5)) }
            try #require(session.phase == .review)
            session.replaceSelection()
        }
        try #require(session.phase == .idle)
        let temporary = board.changeCount
        if scenario == "new-session" { session.start(Preferences()) }
        for _ in 0..<300 where board.changeCount == temporary { try await Task.sleep(for: .milliseconds(10)) }
        #expect(board.string(forType: .string) == "Before")
        #expect(pastes == 1)
        if edit {
            #expect(session.phase == .review)
            #expect(session.busy && !session.canReplace)
            #expect(session.lastText == nil)
            session.copyPreview()
            #expect(board.string(forType: .string) == "Привет")
            #expect(!session.busy)
        } else if scenario == "new-session" {
            #expect(session.phase == .listening)
        } else {
            #expect(session.phase == .needsCopy)
            session.copyLast()
            #expect(board.string(forType: .string) == "Текст")
        }
        session.shutDown()
    }

    @Test(arguments: ["com.openai.codex", "com.jetbrains.pycharm"])
    func reinsertChoosesPasteFromTheNewDestination(bundle: String) throws {
        defer { board.releaseGlobally() }
        let destination = try #require(editor.focus)
        var pastes: [String] = []
        let insertion = TextInsertion(
            pasteboard: board,
            focusedTarget: { [editor] in editor.focus },
            writeSelection: { [editor] _, text in
                editor.writes.append(text)
                return .success
            },
            sendPaste: { [board] _ in
                guard let text = board.string(forType: .string) else { return false }
                pastes.append(text)
                return true
            }
        )
        let session = Dictation(microphone: microphone, worker: worker, insertion: insertion)
        session.start(Preferences(), application: "TextEdit")
        session.release()
        try #require(worker.session).complete("Готово.")
        editor.focus = .init(pid: 201, window: destination.window, field: destination.field,
                             selection: nil, bundleIdentifier: bundle, role: kAXTextAreaRole)
        session.reinsert()
        #expect(editor.writes == ["Готово."])
        #expect(pastes == ["Готово."])
        #expect(session.phase == .idle)
        session.shutDown()
    }

    @Test(arguments: [true, false])
    func pyCharmPastesOnceWithoutEditingTerminalDisplay(handsFree: Bool) throws {
        defer { board.releaseGlobally() }
        let screen = "Ask Codex to do anything"
        let phrase = "Как-то странно это всё работает."
        var display = screen
        var input: [String] = []
        let field = TextInsertion.Target(
            pid: 101, window: AXUIElementCreateApplication(102), field: AXUIElementCreateApplication(103),
            selection: NSRange(location: 1, length: 0), bundleIdentifier: "com.jetbrains.pycharm",
            role: kAXTextAreaRole
        )
        let original = Data([1, 2, 3])
        try #require(board.setData(original, forType: .png))
        let insertion = TextInsertion(
            pasteboard: board, focusedTarget: { field },
            writeSelection: { _, text in
                // In this terminal AX edits the display buffer independently of input.
                display = "A" + text + "sk Codex to do anything"
                return .success
            },
            sendPaste: { [board] pid in
                guard pid == field.pid, let text = board.string(forType: .string) else { return false }
                input.append(text)
                return true
            }
        )
        let controller = Dictation(microphone: microphone, worker: worker, insertion: insertion)
        controller.start(Preferences(), application: "PyCharm")
        if handsFree { controller.enableHandsFree() }
        controller.release()
        let recording = try #require(worker.session)
        recording.complete(phrase)
        recording.complete(phrase)
        #expect(display == screen)
        #expect(input == [phrase])
        #expect(controller.phase == .idle)
        controller.shutDown()
        #expect(board.data(forType: .png) == original)
    }

    private struct StubEditor: TextEditing {
        var answer: String?
        func edit(_ request: EditRequest) async throws -> String {
            guard let answer else { throw EditorError.rejected }
            return answer
        }
    }

    private actor DelayedEditor: TextEditing {
        var pending: CheckedContinuation<String, Never>?
        func edit(_ request: EditRequest) async throws -> String {
            await withCheckedContinuation { pending = $0 }
        }
        func deliver() async {
            while pending == nil { await Task.yield() }
            pending?.resume(returning: "Discard this answer")
            pending = nil
        }
        func waitForStart() async {
            while pending == nil { await Task.yield() }
        }
    }

    private func waitForEdit() async throws {
        for _ in 0..<200 where dictation.phase == .editing {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(dictation.phase != .editing)
    }

    @Test(arguments: [true, false])
    func smartInsertsOnceAndAllowsRecovery(success: Bool) async throws {
        defer { board.releaseGlobally() }
        dictation.editor = StubEditor(answer: success ? "Final." : nil)
        var records = 0
        dictation.onCompletion = { result, _, app, allowed in
            #expect(result.raw == "Um, final.")
            #expect(app == "Test")
            #expect(!allowed)
            records += 1
        }
        dictation.start(Preferences(mode: .smart), application: "Test")
        let session = try #require(worker.session)
        dictation.release()
        session.complete("Um, final.")
        session.complete("Duplicate")
        #expect(dictation.phase == .editing)
        try await waitForEdit()
        #expect(editor.writes == [success ? "Final." : "Um, final."])
        #expect((dictation.lastOriginal ?? dictation.lastText) == "Um, final.")
        #expect(records == 1)
    }

    @Test func lateSmartResponseCannotEscapeCancellation() async throws {
        defer { board.releaseGlobally() }
        let service = DelayedEditor()
        dictation.editor = service
        let first = try start(Preferences(mode: .smart))
        dictation.release()
        first.complete("First")
        try #require(dictation.phase == .editing)
        await service.waitForStart()
        dictation.cancel()
        let next = try start()
        await service.deliver()
        await drainMainQueue()
        dictation.release()
        next.complete("Next")
        #expect(editor.writes == ["Next"])
        #expect(dictation.lastOriginal == nil)
    }

    @Test func voiceShortcutBypassesSmart() throws {
        defer { board.releaseGlobally() }
        dictation.editor = StubEditor(answer: "Changed")
        let first = try start(Preferences(mode: .smart, snippets: [.init(phrase: "signature", replacement: "Sam\nProduct")]))
        dictation.release()
        first.complete("Signature!")
        #expect(editor.writes == ["Sam\nProduct"])
        #expect(!dictation.busy)
    }

    @Test func unavailableSelectionNeverStartsRecording() {
        defer { board.releaseGlobally() }
        dictation.editor = StubEditor(answer: "Changed")
        dictation.start(Preferences(), editSelection: true)
        #expect(microphone.starts == 0)
        #expect(!dictation.busy)
        #expect(editor.writes.isEmpty)
    }

    @Test(arguments: ["replace", "changed", "cancel", "failed", "switched"])
    func editNeedsReviewAndSameSelection(scenario: String) async throws {
        defer { board.releaseGlobally() }
        editor.focus = .init(pid: 101, window: AXUIElementCreateApplication(102),
                             field: AXUIElementCreateApplication(103), selection: NSRange(location: 1, length: 5))
        editor.selected = "Hello"
        dictation.editor = StubEditor(answer: scenario == "failed" ? nil : "Привет")
        dictation.onCompletion = { _, _, _, _ in Issue.record("Selection edit entered history") }
        dictation.start(Preferences(mode: .smart), editSelection: true, allowHistory: true)
        let session = try #require(worker.session)
        #expect(session.preferences.mode == .raw)
        dictation.release()
        session.complete("Переведи на русский.")
        try await waitForEdit()
        #expect(editor.writes.isEmpty)
        if scenario != "failed" {
            try #require(dictation.phase == .review)
            #expect(dictation.preview == "Привет")
        }
        if scenario == "changed" { editor.selected = "Other" }
        if scenario == "switched" { dictation.frontApplicationChanged(to: 222) }
        if scenario == "cancel" { dictation.cancel() }
        dictation.replaceSelection()
        dictation.replaceSelection()
        if scenario == "changed" || scenario == "switched" {
            #expect(!dictation.canReplace)
            dictation.copyPreview()
            #expect(board.string(forType: .string) == "Привет")
        }
        #expect(editor.writes == (scenario == "replace" ? ["Привет"] : []))
        #expect(dictation.preview == nil)
        #expect(dictation.lastText == nil)
        #expect(!dictation.busy)
    }
}
