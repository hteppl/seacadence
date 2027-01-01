import AppKit
import Testing
@testable import Seacadence

@MainActor
struct LiveInputTests {
    @MainActor
    private final class Field {
        var text = "🍎[]"
        var target = TextInsertion.Target(pid: 101, window: AXUIElementCreateApplication(102),
            field: AXUIElementCreateApplication(103), selection: NSRange(location: 3, length: 0), role: kAXTextAreaRole)
        var changed: (@MainActor (TextInsertion.Change) -> Void)?
        var writes: [String] = []
        var writable = true
        var observesFocus = true
        var afterSelection: (() -> Void)?
        var status = AXError.success

        func read(_ range: NSRange) -> String? {
            guard range.location >= 3, NSMaxRange(range) <= text.utf16.count - 1 else {
                Issue.record("Read outside the dictation")
                return nil
            }
            return (text as NSString).substring(with: range)
        }

        func insertion(board: NSPasteboard) -> TextInsertion {
            TextInsertion(pasteboard: board, focusedTarget: { self.target }, writeSelection: { _, text in
                guard let range = self.target.selection else { return .failure }
                if self.status == .attributeUnsupported { return .attributeUnsupported }
                self.writes.append(text)
                self.text = (self.text as NSString).replacingCharacters(in: range, with: text)
                self.target.selection = NSRange(location: range.location + text.utf16.count, length: 0)
                self.changed?(.selection)
                return self.status
            }, sendPaste: { _ in Issue.record("Unexpected paste"); return false },
            readSelection: { _ in self.target.selection.flatMap(self.read) },
            focusEvents: { _, callback in
                self.changed = callback
                return self.observesFocus ? NSObject() : nil
            },
            rangeAccess: .init(canEdit: { _ in self.writable }, read: { _, range in self.read(range) },
                               select: { _, range in
                self.target.selection = range
                self.changed?(.selection)
                self.afterSelection?()
                return .success
            }))
        }
    }

    private let board = NSPasteboard.withUniqueName()
    private let field = Field()
    private let worker = FakeRecognizer()
    private let microphone = FakeRecording()
    private let dictation: Dictation

    init() {
        dictation = Dictation(microphone: microphone, worker: worker, insertion: field.insertion(board: board))
    }

    private func start(_ timing: InsertionTiming = .live, mode: FormattingMode = .raw) throws -> FakeRecognizer.Session {
        dictation.start(Preferences(mode: mode, insertionTiming: timing, recordingOverlay: .hidden))
        return try #require(worker.session)
    }

    @Test func correctsOnlyChangedSuffixAndFinalizesOnce() throws {
        defer { board.releaseGlobally() }
        let before = board.changeCount
        var history: [String] = []
        dictation.onCompletion = { result, _, _, _ in history.append(result.text) }
        let session = try start()
        dictation.enableHandsFree()
        session.update(.draft("Дай"))
        session.update(.draft("Дай три"))
        field.changed?(.selection) // delayed event from the previous write
        session.update(.draft("Дай два 🍏"))
        session.update(.draft("Дай два 🍏"))
        session.update(.draft("Дай два"))
        #expect(field.writes == ["Дай", " три", "два 🍏", ""])
        #expect(field.text == "🍎[Дай два]")
        #expect(history.isEmpty && dictation.lastText == nil && dictation.recentWords.isEmpty)
        dictation.release()
        session.update(.draft("Late"))
        session.complete("Дай два.")
        session.complete("Again")
        #expect(field.writes == ["Дай", " три", "два 🍏", "", "."])
        #expect(field.text == "🍎[Дай два.]")
        #expect(dictation.phase == .idle)
        #expect(history == ["Дай два."])
        #expect(board.changeCount == before)
    }

    @Test func groupsRevisionsAndFlushesRemainder() throws {
        defer { board.releaseGlobally() }
        let session = try start(.threeWords)
        session.update(.draft("one two"))
        #expect(field.writes.isEmpty)
        session.update(.draft("one two three four"))
        session.update(.draft("one two three four five"))
        #expect(field.writes == ["one two three"])
        session.update(.draft("one new three\nfour five six seven"))
        #expect(field.text == "🍎[one new three\nfour five six]")
        dictation.release()
        session.complete("one new three\nfour five six seven")
        #expect(field.writes.last == " seven")
        #expect(field.text == "🍎[one new three\nfour five six seven]")
    }

    @Test(arguments: ["cancel", "shutdown", "silence", "recognition", "microphone"])
    func abortRestoresTheOriginalCaret(reason: String) async throws {
        defer { board.releaseGlobally() }
        let target = field.target
        let session = try start()
        session.update(.draft("🍐 черновик"))
        switch reason {
        case "cancel": dictation.cancel()
        case "shutdown": dictation.shutDown()
        case "silence": dictation.release(); session.complete("")
        case "recognition": session.complete(nil)
        default:
            microphone.fail?()
            await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        }
        session.update(.draft("Late"))
        session.complete("Late")
        #expect(!dictation.busy && dictation.lastText == nil)
        #expect(field.target == target)
        #expect(field.text == "🍎[]")
    }

    @Test(arguments: ["text", "caret", "field", "app", "duringSelection", "timeout"])
    func invalidationNeverRetriesOrPastes(reason: String) throws {
        defer { board.releaseGlobally() }
        let session = try start()
        if reason == "timeout" { field.status = .cannotComplete }
        session.update(.draft("draft"))
        switch reason {
        case "text": field.text = "🍎[other]" // same length, same cursor
        case "caret": field.target.selection = NSRange(location: 0, length: 0)
        case "field": field.changed?(.focus)
        case "app": dictation.frontApplicationChanged(to: 222); dictation.frontApplicationChanged(to: 101)
        case "duringSelection": field.afterSelection = { [weak field] in field?.target.selection = nil }
        default: break
        }
        let expected = field.text
        session.update(.draft("new words"))
        dictation.release()
        session.complete("Final")
        #expect(field.writes == ["draft"])
        #expect(field.text == expected)
        #expect(dictation.phase == .needsCopy && dictation.lastText == "Final")
    }

    @Test func cancelNeverRemovesUserEdits() throws {
        defer { board.releaseGlobally() }
        let session = try start()
        session.update(.draft("Café"))
        field.text = "🍎[Cafe]"
        dictation.cancel()
        #expect(field.text == "🍎[Cafe]")
        #expect(field.writes == ["Café"])
    }

    @Test func refusedCorrectionRestoresCaretAndOffersCopy() throws {
        defer { board.releaseGlobally() }
        let session = try start()
        session.update(.draft("draft"))
        let caret = field.target.selection
        field.status = .attributeUnsupported
        session.update(.draft("correction"))
        #expect(field.target.selection == caret)
        field.status = .success
        dictation.release()
        session.complete("Final")
        #expect(field.text == "🍎[draft]")
        #expect(dictation.phase == .needsCopy)
    }

    @Test func movingTheCursorBackNeverResumesAnAbandonedDraft() throws {
        defer { board.releaseGlobally() }
        let session = try start()
        session.update(.draft("draft"))
        let caret = field.target.selection
        field.target.selection = NSRange(location: 0, length: 0)
        field.changed?(.selection)
        field.target.selection = caret
        session.update(.draft("new words"))
        dictation.cancel()
        #expect(field.writes == ["draft"])
    }

    @Test(arguments: ["selection", "unsupported", "noObserver", "refused", "onRelease", "short"])
    func unavailableOrUnusedDraftKeepsSingleInsertion(reason: String) throws {
        defer { board.releaseGlobally() }
        if reason == "selection" {
            field.text = "🍎[old]"
            field.target.selection = NSRange(location: 3, length: 3)
        }
        field.writable = reason != "unsupported"
        field.observesFocus = reason != "noObserver"
        if reason == "refused" { field.status = .attributeUnsupported }
        let session = try start(reason == "short" ? .threeWords : (reason == "onRelease" ? .onRelease : .live))
        session.update(.draft("brief"))
        field.status = .success
        session.update(.draft("brief phrase"))
        #expect(field.writes.isEmpty)
        dictation.release()
        session.complete("Done")
        #expect(field.writes == ["Done"])
        #expect(field.text == "🍎[Done]")
    }

    @Test(arguments: ["com.apple.Terminal", "com.openai.codex", "com.apple.Safari"])
    func unsupportedEditorsNeverReceiveDrafts(bundle: String) throws {
        defer { board.releaseGlobally() }
        field.target.bundleIdentifier = bundle
        let session = try start()
        #expect(session.preferences.insertionTiming == .onRelease)
        session.update(.draft("do not type"))
        dictation.cancel()
        #expect(field.writes.isEmpty)
    }

    @Test(arguments: InsertionMethod.allCases)
    func onlyDirectMethodsCanStream(method: InsertionMethod) throws {
        defer { board.releaseGlobally() }
        field.target.role = kAXTextFieldRole
        dictation.start(Preferences(insertionMethod: method, insertionTiming: .live))
        let session = try #require(worker.session)
        session.update(.draft("Draft"))
        let live = method == .automatic || method == .direct
        #expect(field.text == (live ? "🍎[Draft]" : "🍎[]"))
        dictation.cancel()
        #expect(field.text == "🍎[]")
    }

    private struct Editor: TextEditing {
        func edit(_ request: EditRequest) async throws -> String { "Final." }
    }

    @Test func liveSmartKeepsCorrectionsOnlyWhileTheSourcePrefixMatches() async throws {
        defer { board.releaseGlobally() }
        dictation.editor = Editor()
        let session = try start(mode: .smart)
        session.update(.draft("Um, well, final."))
        let deadline = ContinuousClock.now + .seconds(3)
        while field.text != "🍎[Final.]", ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(field.text == "🍎[Final.]")
        session.update(.draft("Um, well, final. More"))
        #expect(field.text == "🍎[Final. More]")
        session.update(.draft("Actually, something else."))
        #expect(field.text == "🍎[Actually, something else.]")
        dictation.cancel()
        #expect(field.text == "🍎[]")
    }

    @Test func smartReplacesDraftAndPreservesOriginal() async throws {
        defer { board.releaseGlobally() }
        dictation.editor = Editor()
        let session = try start(mode: .smart)
        session.update(.draft("Um, final"))
        dictation.release()
        session.complete("Um, final.")
        #expect(dictation.phase == .editing)
        #expect(field.text == "🍎[Um, final.]")
        for _ in 0..<100 where dictation.busy { try await Task.sleep(for: .milliseconds(5)) }
        #expect(dictation.phase == .idle && dictation.lastOriginal == "Um, final.")
        #expect(field.text == "🍎[Final.]")
    }

    @Test func cancellingDuringSmartRemovesEvenTheLastPartialGroup() throws {
        defer { board.releaseGlobally() }
        dictation.editor = Editor()
        let session = try start(.threeWords, mode: .smart)
        session.update(.draft("One two three four"))
        #expect(field.text == "🍎[One two three]")
        dictation.release()
        session.complete("One two three four.")
        #expect(dictation.phase == .editing)
        #expect(field.text == "🍎[One two three four.]")
        dictation.cancel()
        #expect(field.text == "🍎[]")
        #expect(dictation.lastText == nil)
    }

    @Test func unicodeChangesNeverSplitAGrapheme() throws {
        defer { board.releaseGlobally() }
        let session = try start()
        session.update(.draft("🇫🇷 café 🧑‍🍳"))
        session.update(.draft("🇫🇷 cafe\u{301} 🧑‍🍳"))
        session.update(.draft("🇫🇷 cafe\u{301} 🧑‍💻"))
        dictation.release()
        session.complete("🇫🇷 cafe\u{301} 🧑‍💻")
        #expect(field.writes == ["🇫🇷 café 🧑‍🍳", "e\u{301} 🧑‍🍳", "🧑‍💻"])
        #expect(field.text.utf16.elementsEqual("🍎[🇫🇷 cafe\u{301} 🧑‍💻]".utf16))
    }

    @Test func suffixEditsUseBoundariesInBothRevisions() {
        defer { board.releaseGlobally() }
        let endings = ["", "ё", "е", "е\u{308}", "🇺", "🇺🇦", "👩", "👩🏽‍💻", "👩🏽‍🍳", "е\u{301}", "\r", "\r\n"]
        let prefix = "🇫🇷 Текст "
        for old in endings {
            for new in endings {
                let source = prefix + old
                let target = prefix + new
                let change = DraftChange(start: 0, from: source, to: target)
                let range = Range(change.range, in: source)
                #expect(range != nil)
                #expect(change.range.location == (old.utf8.elementsEqual(new.utf8) ? source : prefix).utf16.count)
                let result = (source as NSString).replacingCharacters(in: change.range, with: change.replacement)
                #expect(result.utf8.elementsEqual(target.utf8))
            }
        }
    }
}
