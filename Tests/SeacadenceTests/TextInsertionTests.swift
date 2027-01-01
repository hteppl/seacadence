import AppKit
import Testing
@testable import Seacadence

@MainActor
struct TextInsertionTests {
    private func target(
        pid: pid_t = 101, window: pid_t = 102, field: pid_t = 103, cursor: Int = 0, length: Int = 0
    ) -> TextInsertion.Target {
        // Only compare opaque references. No requests are sent to any application.
        .init(
            pid: pid,
            window: AXUIElementCreateApplication(window),
            field: AXUIElementCreateApplication(field),
            selection: NSRange(location: cursor, length: length)
        )
    }

    @Test func rejectsUnsafeEditors() {
        func accepts(
            _ role: String, subrole: String? = nil, enabled: Bool? = nil,
            editable: Bool? = nil, protected: Bool? = nil
        ) -> Bool {
            TextInsertion.accepts(
                role: role, subrole: subrole, enabled: enabled, editable: editable, protected: protected
            )
        }

        #expect(accepts(kAXTextAreaRole))
        #expect(accepts(kAXTextFieldRole, subrole: kAXSearchFieldSubrole))
        #expect(accepts(kAXGroupRole, editable: true))
        #expect(!accepts(kAXGroupRole))
        #expect(!accepts(kAXButtonRole))
        #expect(!accepts(kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole))
        #expect(!accepts(kAXTextFieldRole, protected: true))
        #expect(!accepts(kAXTextAreaRole, editable: false))
        #expect(!accepts(kAXTextAreaRole, enabled: false))
    }

    @Test func requiresSameTargetAndNonemptyText() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target()
        let insertion = TextInsertion(
            pasteboard: board,
            focusedTarget: { editor },
            writeSelection: { _, _ in Issue.record("Unexpected AX write"); return .success },
            sendPaste: { _ in Issue.record("Unexpected paste"); return true }
        )
        let before = board.changeCount
        #expect(!insertion.insert(" \n\t", into: insertion.capture()))
        #expect(!insertion.insert("тест", into: nil))
        #expect(!insertion.insert("тест", into: target(pid: 201)))
        #expect(!insertion.insert("тест", into: target(window: 202)))
        #expect(!insertion.insert("тест", into: target(field: 203)))
        #expect(!insertion.insert("тест", into: target(cursor: 1)))
        #expect(board.changeCount == before)
    }

    @Test func neverRetriesAnAmbiguousWrite() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target()
        let before = board.changeCount
        for result in [AXError.success, .cannotComplete, .invalidUIElement, .failure] {
            var writes = 0
            let insertion = TextInsertion(
                pasteboard: board,
                focusedTarget: { editor },
                writeSelection: { element, text in
                    #expect(element == editor.field)
                    #expect(text == "Привет")
                    writes += 1
                    return result
                },
                sendPaste: { _ in Issue.record("Unexpected paste"); return true }
            )
            #expect(insertion.insert("Привет", into: editor) == (result == .success))
            #expect(writes == 1)
        }
        #expect(board.changeCount == before)
    }

    @Test(arguments: [true, false])
    func codexUsesOnePasteEvenWhenAXWouldReportSuccess(exposesRange: Bool) throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setString("Before", forType: .string))
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        field.string = "[replace]"
        field.setSelectedRange(NSRange(location: 1, length: 7))
        let destination = TextInsertion.Target(
            pid: 101, window: AXUIElementCreateApplication(102), field: AXUIElementCreateApplication(103),
            selection: exposesRange ? field.selectedRange() : nil, bundleIdentifier: "com.openai.codex"
        )
        var pastes = 0
        let insertion = TextInsertion(
            pasteboard: board, focusedTarget: { destination },
            writeSelection: { _, _ in Issue.record("Unexpected direct AX mutation"); return .success },
            sendPaste: { pid in
                #expect(pid == destination.pid)
                pastes += 1
                return field.readSelection(from: board, type: .string)
            }
        )
        #expect(insertion.insert("Проверь GitHub Actions.", into: insertion.capture()))
        #expect(field.string == "[Проверь GitHub Actions.]")
        #expect(pastes == 1)
        insertion.restoreClipboardIfNeeded()
        #expect(board.string(forType: .string) == "Before")
    }

    @Test(arguments: ["com.openai.codex", "com.jetbrains.pycharm"])
    func pasteOnlyEditorsRejectFocusChangesAndFailedPasteWithoutAXRetry(bundle: String) {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Keep", forType: .string)
        var destination = target()
        destination.bundleIdentifier = bundle
        destination.role = kAXTextAreaRole
        var attempts = 0
        let insertion = TextInsertion(
            pasteboard: board, focusedTarget: { destination },
            writeSelection: { _, _ in Issue.record("Failed paste must not trigger AX"); return .success },
            sendPaste: { _ in attempts += 1; return false }
        )
        var previous = target(field: 404)
        previous.bundleIdentifier = bundle
        previous.role = kAXTextAreaRole
        #expect(!insertion.insert("Hello", into: previous))
        #expect(attempts == 0)
        #expect(!insertion.insert("Hello", into: destination))
        #expect(attempts == 1)
        #expect(board.string(forType: .string) == "Keep")
    }

    @Test(arguments: ["\n", "\r", "\t", "\u{1B}", "\u{2028}", "\u{2029}"])
    func pyCharmDoesNotSubmitLinesOrControlCharacters(separator: String) {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var editor = target()
        editor.bundleIdentifier = "com.jetbrains.pycharm"
        editor.role = kAXTextAreaRole
        let insertion = TextInsertion(
            pasteboard: board, focusedTarget: { editor },
            writeSelection: { _, _ in Issue.record("Unexpected direct AX mutation"); return .success },
            sendPaste: { _ in Issue.record("Potential terminal command"); return true }
        )
        let before = board.changeCount
        #expect(!insertion.insert("Один" + separator + "Два", into: editor))
        #expect(board.changeCount == before)
    }

    @Test(arguments: ["com.apple.TextEdit", "com.jetbrains.pycharm"])
    func unrelatedFieldsStillPreferDirectSelection(bundle: String) {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var destination = target()
        destination.bundleIdentifier = bundle
        destination.role = bundle == "com.jetbrains.pycharm" ? kAXTextFieldRole : kAXTextAreaRole
        var writes = 0
        let insertion = TextInsertion(
            pasteboard: board, focusedTarget: { destination },
            writeSelection: { _, _ in writes += 1; return .success },
            sendPaste: { _ in Issue.record("Unexpected paste"); return true }
        )
        let before = board.changeCount
        #expect(insertion.insert("Текст", into: destination))
        #expect(writes == 1)
        #expect(board.changeCount == before)
    }

    @Test func restoresAllRepresentationsAndItems() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        let second = NSPasteboardItem()
        let custom = NSPasteboard.PasteboardType("org.example.data")
        let bytes = Data([1, 0, 3])
        first.setString("First", forType: .string)
        first.setData(bytes, forType: custom)
        second.setString("Second", forType: .string)
        try #require(board.writeObjects([first, second]))
        let editor = target()
        var pastes = 0
        let insertion = TextInsertion(
            pasteboard: board,
            focusedTarget: { editor },
            writeSelection: { _, _ in .attributeUnsupported },
            sendPaste: { pid in
                #expect(pid == editor.pid)
                #expect(board.string(forType: .string) == "Слово")
                pastes += 1
                return true
            }
        )
        #expect(insertion.insert("Слово", into: editor))
        #expect(!insertion.insert("Ещё", into: editor))
        #expect(pastes == 1)
        insertion.restoreClipboardIfNeeded()
        let items = try #require(board.pasteboardItems)
        try #require(items.count == 2)
        #expect(items[0].string(forType: .string) == "First")
        #expect(items[0].data(forType: custom) == bytes)
        #expect(items[1].string(forType: .string) == "Second")
    }

    @Test func respectsLaterCopiesAndConcealedItems() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target()
        let insertion = TextInsertion(
            pasteboard: board,
            focusedTarget: { editor },
            writeSelection: { _, _ in .notImplemented },
            sendPaste: { _ in true }
        )
        #expect(insertion.insert("Временно", into: editor))
        insertion.copy("Сохранить")
        insertion.restoreClipboardIfNeeded()
        #expect(board.string(forType: .string) == "Сохранить")

        board.clearContents()
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        let before = board.changeCount
        #expect(!insertion.insert("Временно", into: editor))
        #expect(board.changeCount == before)
    }

    @Test func restoresImmediatelyOnFailureOrLateFocusChange() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        let editor = target()
        for changeFocus in [false, true] {
            var sent = false
            let insertion = TextInsertion(
                pasteboard: board,
                focusedTarget: {
                    if changeFocus, board.string(forType: .string) == "Temporary" { return nil }
                    return editor
                },
                writeSelection: { _, _ in .attributeUnsupported },
                sendPaste: { _ in sent = true; return false }
            )
            #expect(!insertion.insert("Temporary", into: editor))
            #expect(sent == !changeFocus)
            #expect(board.string(forType: .string) == "Original")
        }
    }

    @Test func selectionIsOnlyReadOnExplicitRequestAndNeverCopied() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let before = board.changeCount
        let text = "  Исходный текст 👋  "
        let editor = target(length: text.utf16.count)
        var reads = 0
        let insertion = TextInsertion(
            pasteboard: board,
            focusedTarget: { editor },
            writeSelection: { _, _ in .success },
            readSelection: { field in
                #expect(field == editor.field)
                reads += 1
                return text
            }
        )
        let captured = insertion.capture()
        #expect(insertion.insert("Обычная диктовка", into: captured))
        #expect(reads == 0)
        #expect(insertion.selectedText(in: captured) == text)
        #expect(reads == 1)
        #expect(board.changeCount == before)
    }

    @Test func unsafeOrOversizedSelectionIsNeverRead() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for length in [0, 4_001] {
            let editor = target(length: length)
            let insertion = TextInsertion(
                pasteboard: board,
                focusedTarget: { editor },
                readSelection: { _ in
                    Issue.record("Unexpected AX read")
                    return nil
                }
            )
            #expect(insertion.selectedText(in: nil) == nil)
            #expect(insertion.selectedText(in: editor) == nil)
            #expect(insertion.selectedText(in: target(cursor: 1, length: 4)) == nil)
        }
    }

    @Test func selectionIsValidatedBeforeAndAfterReading() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target(length: 4_000)
        let text = String(repeating: "я", count: 4_000)
        for loseFocus in [false, true] {
            var current: TextInsertion.Target? = editor
            let insertion = TextInsertion(
                pasteboard: board,
                focusedTarget: { current },
                readSelection: { _ in
                    if loseFocus { current = nil }
                    return text
                }
            )
            #expect(insertion.selectedText(in: editor) == (loseFocus ? nil : text))
        }
        let stale = TextInsertion(pasteboard: board, focusedTarget: { editor }, readSelection: { _ in "Изменено" })
        #expect(stale.selectedText(in: editor) == nil)
    }

    @MainActor
    private final class Events {
        var callbacks: [@MainActor (TextInsertion.Change) -> Void] = []
        weak var subscription: NSObject?

        func observe(_ target: TextInsertion.Target, changed: @escaping @MainActor (TextInsertion.Change) -> Void) -> AnyObject? {
            callbacks.append(changed)
            let token = NSObject()
            subscription = token
            return token
        }
    }

    @Test func aChangeAndReturnInvalidatesTheOriginalDestinationOnce() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target()
        let events = Events()
        let insertion = TextInsertion(pasteboard: board, focusedTarget: { editor }, focusEvents: events.observe)
        var count = 0
        insertion.watch(editor) { count += 1 }
        try #require(events.subscription != nil)
        let changed = try #require(events.callbacks.first)
        // The editor already reports the original field again when AX delivers these events.
        changed(.focus)
        changed(.selection)
        #expect(count == 1)
        #expect(events.subscription == nil)
    }

    @Test func replacingAndStoppingAWatchIgnoresQueuedEvents() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target()
        let events = Events()
        let insertion = TextInsertion(pasteboard: board, focusedTarget: { editor }, focusEvents: events.observe)
        var count = 0
        insertion.watch(editor) { count += 1 }
        insertion.watch(editor) { count += 1 }
        try #require(events.callbacks.count == 2)
        events.callbacks[0](.focus)
        #expect(count == 0)
        #expect(events.subscription != nil)
        insertion.stopWatching()
        insertion.stopWatching()
        events.callbacks[1](.selection)
        #expect(count == 0)
        #expect(events.subscription == nil)
        insertion.watch(nil) { count += 1 }
        #expect(events.callbacks.count == 2)
    }

    @Test func focusChangeDuringRegistrationInvalidatesImmediately() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target()
        let events = Events()
        let insertion = TextInsertion(pasteboard: board, focusedTarget: { nil }, focusEvents: events.observe)
        var invalidated = false
        insertion.watch(editor) { invalidated = true }
        #expect(invalidated)
        #expect(events.subscription == nil)
    }

    @Test func watchDoesNotRetainTheOwnerOrItsCallbackAfterTeardown() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target()
        let events = Events()
        weak var owner: TextInsertion?
        weak var context: NSObject?
        do {
            let insertion = TextInsertion(pasteboard: board, focusedTarget: { editor }, focusEvents: events.observe)
            owner = insertion
            let object = NSObject()
            context = object
            insertion.watch(editor) { [object] in
                _ = object
                Issue.record("Unexpected callback after teardown")
            }
        }
        let stale = try #require(events.callbacks.first)
        stale(.focus)
        #expect(owner == nil)
        #expect(context == nil)
        #expect(events.subscription == nil)
    }
}
