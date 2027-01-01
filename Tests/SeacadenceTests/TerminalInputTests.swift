import AppKit
import Testing
@testable import Seacadence

@MainActor
struct TerminalInputTests {
    @MainActor
    private final class Prompt {
        let board = NSPasteboard.withUniqueName()
        var target = TextInsertion.Target(pid: 100, window: AXUIElementCreateApplication(101),
            field: AXUIElementCreateApplication(102), selection: NSRange(location: 3, length: 0),
            bundleIdentifier: "com.jetbrains.pycharm", role: kAXTextAreaRole)
        var text = ">>>"
        var pastes: [String] = []
        var readsPasteboard = true
        var echoes = true
        var redrawDelay: Duration?
        var output = ""
        var exposesRange = true
        var readableLimit = Int.max
        var erasures = 0
        var changed: (@MainActor (TextInsertion.Change) -> Void)?

        func insertion() -> TextInsertion {
            board.setString("Before", forType: .string)
            return TextInsertion(pasteboard: board, focusedTarget: { self.target }, writeSelection: { _, _ in
                Issue.record("AX must never mutate terminal output")
                return .failure
            }, sendPaste: { pid in
                #expect(pid == self.target.pid)
                guard self.readsPasteboard else { return true }
                guard let text = self.board.string(forType: .string) else { return false }
                self.pastes.append(text)
                if let delay = self.redrawDelay {
                    Task {
                        try await Task.sleep(for: delay)
                        self.append(text)
                    }
                } else {
                    self.append(text)
                }
                return true
            }, focusEvents: { _, callback in
                self.changed = callback
                return NSObject()
            }, rangeAccess: .init(canEdit: { _ in false }, read: { _, range in
                guard self.exposesRange, range.length <= self.readableLimit else { return nil }
                guard range.location >= 3 + self.output.utf16.count, NSMaxRange(range) <= self.text.utf16.count,
                      NSMaxRange(range) == self.target.selection?.location else {
                    Issue.record("Unexpected terminal read")
                    return nil
                }
                return (self.text as NSString).substring(with: range)
            }, select: { _, _ in Issue.record("Unexpected terminal selection"); return .failure }),
            sendBackspace: { pid in
                #expect(pid == self.target.pid)
                self.erasures += 1
                if self.echoes {
                    self.text.removeLast()
                    self.target.selection?.location -= 1
                    self.changed?(.selection)
                }
                return true
            })
        }

        private func append(_ addition: String) {
            text += addition
            if echoes { target.selection?.location += addition.utf16.count }
            changed?(.selection)
        }

        func redraw(_ header: String) {
            text = header + text.dropFirst(output.count)
            target.selection?.location += header.utf16.count - output.utf16.count
            output = header
            changed?(.selection)
        }
    }

    private let prompt = Prompt()
    private let worker = FakeRecognizer()
    private let dictation: Dictation

    init() {
        dictation = Dictation(microphone: FakeRecording(), worker: worker, insertion: prompt.insertion())
    }

    private func start(_ timing: InsertionTiming = .live, method: InsertionMethod = .automatic) throws -> FakeRecognizer.Session {
        dictation.start(Preferences(mode: .raw, insertionMethod: method, insertionTiming: timing, recordingOverlay: .hidden))
        return try #require(worker.session)
    }

    private func wait(until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !done(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(done())
    }

    @Test(arguments: ["com.jetbrains.pycharm", "com.jetbrains.intellij"])
    func insertsDuringHoldAndNeverRepastesFinalText(bundle: String) async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.target.bundleIdentifier = bundle
        let session = try start()
        #expect(session.preferences.insertionTiming == .live)
        session.update(.draft("Привет."))
        #expect(prompt.text == ">>>Привет")
        #expect(dictation.phase == .listening)
        session.update(.draft("Привет, я."))
        session.update(.draft("Привет, я здесь."))
        try await wait { self.prompt.text == ">>>Привет, я здесь" }
        #expect(dictation.phase == .listening)
        dictation.release()
        session.complete("Привет, я здесь!")
        try await wait { !self.dictation.busy }
        #expect(prompt.pastes == ["Привет", ", я здесь", "!"])
        #expect(prompt.text == ">>>Привет, я здесь!")
        #expect(prompt.board.string(forType: .string) == "Before")
        #expect(dictation.phase == .idle && prompt.erasures == 0)
    }

    @Test func correctsOnlyVerifiedTerminalSuffix() async throws {
        defer { prompt.board.releaseGlobally() }
        let session = try start(method: .paste)
        session.update(.draft("Дай три"))
        session.update(.draft("Дай два"))
        try await wait { self.prompt.text == ">>>Дай два" }
        #expect(prompt.erasures == 3)
        dictation.release()
        session.complete("Дай два.")
        try await wait { !self.dictation.busy }
        #expect(prompt.text == ">>>Дай два.")
        #expect(dictation.phase == .idle)
    }

    @Test(arguments: [true, false])
    func anUnstableWordNeverBlocksTheRemainingDictation(hasCaret: Bool) async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.exposesRange = false
        if !hasCaret { prompt.target.selection = nil }
        let session = try start()
        for hypothesis in ["Привет", "Привет, я буду.", "Привет, я буду через вас.",
                           "Привет, я буду через десять минут.", "Привет, я буду через десять минут. Ты уже"] {
            session.update(.draft(hypothesis, committed: ""))
        }
        try await wait { self.prompt.text.hasSuffix("десять минут") }
        #expect(!prompt.pastes.contains(where: { $0.contains("вас") }))
        dictation.release()
        let final = "Привет, я буду через десять минут. Ты уже заказал кофе?"
        session.complete(final)
        try await wait { !self.dictation.busy }
        #expect(prompt.text == ">>>" + final)
        #expect(dictation.phase == .idle && prompt.erasures == 0)
    }

    @Test func readablePromptDoesNotEraseWordsForAnUnconfirmedGuess() async throws {
        defer { prompt.board.releaseGlobally() }
        let session = try start()
        let beginning = "Сначала проверь"
        session.update(.draft(beginning, committed: beginning))
        try await wait { self.prompt.board.string(forType: .string) == "Before" }
        // The text is readable now. A single unstable revision could previously
        // trigger a paste followed by a separate delete for every character.
        session.update(.draft("Сначала проверь черновик.", committed: ""))
        session.update(.draft("Сначала проверка.", committed: ""))
        session.update(.draft("Сначала проверь ответ.", committed: ""))
        session.update(.draft("Сначала проверь ответ ещё.", committed: ""))
        try await wait { self.prompt.text == ">>>Сначала проверь ответ" }
        #expect(dictation.phase == .listening && prompt.erasures == 0)
        dictation.release()
        session.complete("Сначала проверь ответ ещё раз.")
        try await wait { !self.dictation.busy }
        #expect(prompt.text == ">>>Сначала проверь ответ ещё раз.")
        #expect(dictation.phase == .idle && prompt.erasures == 0)
        #expect(prompt.pastes == [beginning, " ответ", " ещё раз."])
    }

    @Test func aDroppedWordDoesNotBlockOrDuplicateTheRestOfTheSentence() async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.exposesRange = false
        let session = try start()
        let beginning = "Начало. Хочу увидеть эту фразу"
        let final = "Начало. Увидеть эту фразу целиком до конца."
        session.update(.draft(beginning, committed: beginning))
        dictation.release()
        session.complete(final)
        try await wait { !self.dictation.busy }
        #expect(prompt.pastes == [beginning, " целиком до конца."])
        #expect(prompt.erasures == 0)
        #expect(dictation.phase == .needsCopy && dictation.copyReason == "Review earlier words")
        #expect(dictation.lastText == final)
    }

    @Test(arguments: ["Эту фразу эту фразу дальше.", "Без связи с началом диктовки.",
                      "Раз два три четыре пять шесть эту фразу дальше."])
    func uncertainContinuationNeverPastesAnUnrelatedSuffix(_ final: String) async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.exposesRange = false
        let session = try start()
        let beginning = "Проверь эту фразу"
        session.update(.draft(beginning, committed: beginning))
        dictation.release()
        session.complete(final)
        try await wait { !self.dictation.busy }
        #expect(prompt.pastes == [beginning] && prompt.erasures == 0)
        #expect(dictation.phase == .needsCopy && dictation.lastText == final)
    }

    @Test func aLongPromptCanScrollBeyondTheReadableRange() async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.readableLimit = 64
        let session = try start()
        let beginning = "Сначала проверим"
        let body = beginning + String(repeating: " длинную строку", count: 25)
        session.update(.draft(beginning, committed: beginning))
        try await wait { self.prompt.board.string(forType: .string) == "Before" }
        session.update(.draft(body, committed: body))
        try await wait { self.prompt.text.hasSuffix("строку") }
        dictation.release()
        session.complete(body + " до конца.")
        try await wait { !self.dictation.busy }
        #expect(prompt.text == ">>>" + body + " до конца.")
        #expect(dictation.phase == .idle && prompt.erasures == 0)
    }

    @Test func clipboardReadPrecedesTerminalRedraw() async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.redrawDelay = .milliseconds(210)
        let session = try start()
        session.update(.draft("Дай"))
        try await wait { self.prompt.text == ">>>Дай" }
        session.update(.draft("Дай ответ"))
        dictation.release()
        session.complete("Дай ответ.")
        try await wait { !self.dictation.busy && self.prompt.text == ">>>Дай ответ." }
        #expect(dictation.phase == .idle)
        #expect(prompt.erasures == 0)
    }

    @Test func scrollingOutputMovesThePromptDuringDictation() async throws {
        defer { prompt.board.releaseGlobally() }
        let session = try start()
        prompt.redraw("Working…\n")
        session.update(.draft("Дай"))
        try await wait { self.prompt.text.hasSuffix("Дай") && self.prompt.board.string(forType: .string) == "Before" }
        prompt.redraw("Output\nMore output\n")
        session.update(.draft("Дай три"))
        try await wait { self.prompt.text.hasSuffix("Дай три") }
        session.update(.draft("Дай два файла"))
        dictation.release()
        session.complete("Дай два файла.")
        try await wait { !self.dictation.busy }
        #expect(prompt.text == "Output\nMore output\n>>>Дай два файла.")
        #expect(dictation.phase == .idle)
    }

    @Test func movingToIdenticalOlderTextDoesNotAuthorizeDeletion() async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.text += "кот"
        prompt.target.selection?.location += 3
        let session = try start()
        session.update(.draft("кот"))
        try await wait { self.prompt.board.string(forType: .string) == "Before" }
        prompt.target.selection?.location -= 3
        prompt.changed?(.selection)
        dictation.release()
        session.complete("кит")
        try await wait { !self.dictation.busy }
        #expect(prompt.text == ">>>коткот" && prompt.erasures == 0)
        #expect(dictation.phase == .needsCopy)
    }

    @Test func clipboardReadWithoutAnyCaretMovementIsNotConfirmation() async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.readsPasteboard = false
        let session = try start()
        session.update(.draft("Test"))
        #expect(prompt.board.string(forType: .string) == "Test")
        dictation.release()
        session.complete("Test")
        try await wait { !self.dictation.busy }
        #expect(dictation.copyReason == "Check terminal input")
        #expect(prompt.text == ">>>" && dictation.phase == .needsCopy)
    }

    @Test func wrappingThePromptStillAllowsEditsOnTheLastRow() async throws {
        defer { prompt.board.releaseGlobally() }
        let session = try start()
        session.update(.draft("Напиши длинное сообщение"))
        try await wait { self.prompt.board.string(forType: .string) == "Before" }
        prompt.text = ">>>Напиши длинное\n  сообщение"
        prompt.target.selection?.location = prompt.text.utf16.count
        prompt.changed?(.selection)
        session.update(.draft("Напиши длинное сообщение для меня"))
        try await wait { self.prompt.text.hasSuffix("для меня") }
        dictation.release()
        session.complete("Напиши длинное сообщение для него.")
        try await wait { !self.dictation.busy }
        #expect(prompt.text == ">>>Напиши длинное\n  сообщение для него.")
        #expect(dictation.phase == .idle)
        #expect(prompt.erasures == 4)
    }

    private actor Editor: TextEditing {
        private(set) var requests = 0
        func edit(_ request: EditRequest) async throws -> String {
            requests += 1
            return "Покажи сначала отчёт."
        }
    }

    @Test func smartCanMoveWordsDuringAPauseAndReuseItsAnswer() async throws {
        defer { prompt.board.releaseGlobally() }
        let editor = Editor()
        dictation.editor = editor
        dictation.start(Preferences(mode: .smart, insertionTiming: .live))
        let session = try #require(worker.session)
        let spoken = "Покажи отчёт сначала."
        session.update(.draft(spoken))
        #expect(prompt.text == ">>>Покажи отчёт сначала")
        try await wait { self.prompt.text == ">>>Покажи сначала отчёт" }
        #expect(dictation.phase == .listening)
        #expect(dictation.lastText == nil)
        // The recognizer can confirm the same text after Smart has already
        // edited it. This must not trigger a second model invocation.
        session.update(.draft(spoken, committed: spoken))
        dictation.release()
        session.complete(spoken)
        try await wait { !self.dictation.busy }
        #expect(await editor.requests == 1)
        #expect(prompt.text == ">>>Покажи сначала отчёт.")
        #expect(dictation.phase == .idle && dictation.lastOriginal == spoken)
    }

    @Test func smartNeverAddsWordsByIndexToAnUnverifiablePrompt() async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.exposesRange = false
        dictation.editor = Editor()
        dictation.start(Preferences(mode: .smart, insertionTiming: .live))
        let session = try #require(worker.session)
        session.update(.draft("Отчёт сначала"))
        dictation.release()
        session.complete("Отчёт сначала покажи.")
        try await wait { !self.dictation.busy }
        #expect(prompt.pastes == ["Отчёт сначала"])
        #expect(prompt.erasures == 0)
        #expect(dictation.lastText == "Покажи сначала отчёт.")
        #expect(dictation.phase == .needsCopy && dictation.copyReason == "Can’t revise terminal draft")
    }

    @Test func anEditWithAnUnchangedCaretStopsAllTerminalWrites() async throws {
        defer { prompt.board.releaseGlobally() }
        let session = try start()
        session.update(.draft("draft"))
        try await wait { self.prompt.board.string(forType: .string) == "Before" }
        prompt.text = ">>>other"
        session.update(.draft("draft suffix"))
        dictation.release()
        session.complete("revised")
        try await wait { !self.dictation.busy }
        #expect(prompt.text == ">>>other")
        #expect(prompt.erasures == 0)
        #expect(dictation.phase == .needsCopy)
    }

    @Test func noMoreDeletionsWhenTheTerminalStopsEchoing() async throws {
        defer { prompt.board.releaseGlobally() }
        let session = try start()
        session.update(.draft("original"))
        try await wait { self.prompt.board.string(forType: .string) == "Before" }
        prompt.echoes = false
        session.update(.draft("replacement"))
        dictation.release()
        session.complete("replacement")
        try await wait { !self.dictation.busy }
        #expect(prompt.erasures == 1)
        #expect(prompt.text == ">>>original")
        #expect(dictation.phase == .needsCopy)
    }

    @Test func aReadableCaretWithoutTextIsNotEnoughForBackspace() async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.exposesRange = false
        let session = try start()
        session.update(.draft("wrong"))
        dictation.release()
        session.complete("correct")
        try await wait { !self.dictation.busy }
        #expect(prompt.erasures == 0)
        #expect(prompt.text == ">>>wrong")
        #expect(dictation.phase == .needsCopy)
    }

    @Test(arguments: [true, false])
    func stationaryOrMissingCursorIsAppendOnly(stationary: Bool) async throws {
        defer { prompt.board.releaseGlobally() }
        if !stationary { prompt.target.selection = nil }
        prompt.echoes = false
        let session = try start()
        session.update(.draft("Первое слово."))
        session.update(.draft("Другое слово здесь."))
        try await wait { self.prompt.text == ">>>Первое слово здесь" }
        dictation.release()
        session.complete("Другое слово здесь.")
        try await wait { !self.dictation.busy }
        #expect(prompt.erasures == 0)
        #expect(prompt.text == ">>>Первое слово здесь.")
        #expect(dictation.phase == .needsCopy)
        #expect(dictation.lastText == "Другое слово здесь.")
    }

    @Test func groupedTerminalFinishesWithOnlyTheRemainingWords() async throws {
        defer { prompt.board.releaseGlobally() }
        let session = try start(.threeWords)
        session.update(.draft("one two"))
        #expect(prompt.text == ">>>")
        session.update(.draft("one two three four"))
        #expect(prompt.text == ">>>one two three")
        dictation.release()
        session.complete("one two three four.")
        try await wait { !self.dictation.busy }
        #expect(prompt.text == ">>>one two three four.")
        #expect(prompt.pastes == ["one two three", " four."])
    }

    @Test(arguments: ["input", "focus", "clipboard", "tab", "newline", "escape"])
    func interruptionDiscardsPendingFragments(reason: String) async throws {
        defer { prompt.board.releaseGlobally() }
        let session = try start()
        session.update(.draft("first"))
        session.update(.draft("first second"))
        switch reason {
        case "input": dictation.externalInput()
        case "focus": prompt.changed?(.focus)
        case "clipboard":
            prompt.board.clearContents()
            prompt.board.setString("New", forType: .string)
        case "escape": dictation.cancel()
        default: break
        }
        dictation.release()
        session.complete(reason == "newline" ? "first\nsecond" : reason == "tab" ? "first\tsecond" : "first second")
        try await wait { !self.dictation.busy && self.prompt.board.string(forType: .string) != "first" }
        #expect(prompt.erasures == 0)
        #expect(prompt.pastes == ["first"])
        #expect(prompt.board.string(forType: .string) == (reason == "clipboard" ? "New" : "Before"))
        #expect(dictation.phase == (reason == "escape" ? .idle : .needsCopy))
    }

    @Test func unreadFragmentNeverGetsReplacedByALaterOne() async throws {
        defer { prompt.board.releaseGlobally() }
        prompt.readsPasteboard = false
        let session = try start()
        session.update(.draft("Hello"))
        session.update(.draft("Hello World"))
        dictation.release()
        session.complete("Hello World.")
        try await wait { !self.dictation.busy }
        #expect(prompt.pastes.isEmpty && prompt.erasures == 0)
        #expect(dictation.phase == .needsCopy)
        #expect(prompt.board.string(forType: .string) == "Before")
    }
}
