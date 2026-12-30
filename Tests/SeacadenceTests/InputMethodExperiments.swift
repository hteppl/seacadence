import AppKit
import Testing
@testable import Seacadence

/// Local payload fidelity and document changes are separate checks. No event is
/// sent to the system, and the text views are never attached to a window or another app.
@Suite(.serialized)
@MainActor
struct InputMethodExperiments {
    enum Sample: String, CaseIterable, Sendable {
        case russian, english, ukrainian, emoji, decomposed, multiline, long

        var text: String {
            switch self {
            case .russian: "Проверь ещё раз GitHub Actions."
            case .english: "Review Xcode's pull request #42."
            case .ukrainian: "Їжак і ґава чекають біля під’їзду."
            case .emoji: "👩🏽‍💻 🇺🇦 🌊"
            case .decomposed: "Cafe\u{301} и\u{306} е\u{308} і\u{308}"
            case .multiline: "First line\nДруга\tстрока\nТретя"
            case .long: String(repeating: "ёяїx", count: 2_048) + "👩🏽‍💻"
            }
        }
    }

    @Test(arguments: Sample.allCases)
    func unicodePayloadSurvivesLocalEventConversion(_ sample: Sample) throws {
        _ = NSApplication.shared
        let source = try #require(CGEventSource(stateID: .privateState))
        let event = try #require(CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true))
        event.flags = []
        let units = Array(sample.text.utf16)
        units.withUnsafeBufferPointer { buffer in
            event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!)
        }
        let data = try #require(event.data)
        let decoded = try #require(CGEvent(withDataAllocator: nil, data: data))
        for payload in [event, decoded] {
            var length = 0
            payload.keyboardGetUnicodeString(maxStringLength: 0, actualStringLength: &length, unicodeString: nil)
            try #require(length == units.count)
            var buffer = [UInt16](repeating: 0, count: length)
            buffer.withUnsafeMutableBufferPointer {
                payload.keyboardGetUnicodeString(maxStringLength: $0.count, actualStringLength: &length,
                                                 unicodeString: $0.baseAddress)
            }
            #expect(buffer == units)
            let characters = try #require(NSEvent(cgEvent: payload)?.characters)
            // String equality alone would accept canonical normalization.
            #expect(characters.utf16.elementsEqual(units))
        }
    }

    enum Method: String, CaseIterable, Sendable {
        case accessibility, privatePasteboard, insertText
    }

    private func makeEditor() -> NSTextView {
        _ = NSApplication.shared
        let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 540, height: 100))
        editor.isRichText = false
        editor.isEditable = true
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        return editor
    }

    private func apply(_ method: Method, text: String, to editor: NSTextView) throws -> Bool? {
        switch method {
        case .accessibility:
            editor.setAccessibilitySelectedText(text)
        case .privatePasteboard:
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            try #require(board.setString(text, forType: .string))
            let stored = try #require(board.string(forType: .string))
            #expect(stored.utf16.elementsEqual(text.utf16))
            return editor.readSelection(from: board, type: .string)
        case .insertText:
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
        return nil
    }

    // Only the test's own NSTextView is read. A matching caret alone cannot
    // establish what text was committed or whether a terminal accepted it.
    private func matches(_ text: String, at start: Int, in editor: NSTextView) -> Bool {
        let span = NSRange(location: start, length: text.utf16.count)
        guard NSMaxRange(span) <= editor.accessibilityNumberOfCharacters(),
              let actual = editor.accessibilityString(for: span) else { return false }
        let caret = NSRange(location: NSMaxRange(span), length: 0)
        return actual.utf16.elementsEqual(text.utf16) && editor.accessibilitySelectedTextRange() == caret
    }

    @Test(arguments: Method.allCases, Sample.allCases)
    func localEditorInsertsAndReplacesExactlyOnce(_ method: Method, _ sample: Sample) throws {
        let editor = makeEditor()
        let prefix = "🌊["
        let suffix = "]✓"
        let text = sample.text
        for selected in ["", "заміна 👩🏽‍💻"] {
            editor.string = prefix + selected + suffix
            let range = NSRange(location: prefix.utf16.count, length: selected.utf16.count)
            editor.setSelectedRange(range)
            try #require(editor.accessibilitySelectedTextRange() == range)
            let read = try apply(method, text: text, to: editor)
            if let read { #expect(read) }
            #expect(editor.string.utf16.elementsEqual((prefix + text + suffix).utf16))
            #expect(matches(text, at: range.location, in: editor))
            #expect(editor.window == nil)
        }
    }

    @MainActor
    private final class Veto: NSObject, NSTextViewDelegate {
        var attempted = false

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                      replacementString: String?) -> Bool {
            attempted = true
            return false
        }
    }

    @Test(arguments: Method.allCases)
    func editorVetoIsDetectedByReadingBackTheIntendedRange(_ method: Method) throws {
        let editor = makeEditor()
        editor.string = "[old]"
        editor.setSelectedRange(NSRange(location: 1, length: 3))
        let veto = Veto()
        editor.delegate = veto
        // readSelection can return true even if the delegate rejected the edit.
        // The return value is deliberately not treated as proof of insertion.
        _ = try apply(method, text: "new", to: editor)
        #expect(veto.attempted)
        #expect(editor.string == "[old]")
        #expect(!matches("new", at: 1, in: editor))
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        #expect(matches("old", at: 1, in: editor))
        #expect(!matches("new", at: 1, in: editor))
    }
}

extension InputMethodExperiments {
    @MainActor
    private final class ChangeCounter: NSObject, NSTextViewDelegate {
        var attempts = 0

        func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange,
                      replacementString: String?) -> Bool {
            attempts += 1
            return true
        }
    }

    /// Calls only the local responder. This bypasses the window server, event taps,
    /// custom terminal keymaps and cross-process delivery limits.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_KEY_TESTS"] == "1"))
    func directKeyDownAndUpInAnUnattachedTextView() throws {
        let editor = makeEditor()
        let source = try #require(CGEventSource(stateID: .privateState))
        let boundaries = [19, 20, 21, 80].map { String(repeating: "я", count: $0) }
        let phrases = ["Привет, мир!", "Привіт 👩🏽‍💻", "Review PR #42."]
        for text in phrases + boundaries + Sample.allCases.map(\.text) {
            let units = Array(text.utf16)
            for selected in ["", "заміна 🌊"] {
                editor.string = "[" + selected + "]"
                editor.setSelectedRange(NSRange(location: 1, length: selected.utf16.count))
                let counter = ChangeCounter()
                editor.delegate = counter
                defer { editor.delegate = nil }
                for down in [true, false] {
                    let event = try #require(CGEvent(keyboardEventSource: source,
                                                     virtualKey: UnicodeInput.virtualKey, keyDown: down))
                    event.flags = []
                    if down {
                        units.withUnsafeBufferPointer { buffer in
                            event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer.baseAddress!)
                        }
                    }
                    let local = try #require(NSEvent(cgEvent: event))
                    try #require(editor.window == nil)
                    if down { editor.keyDown(with: local) }
                    else { editor.keyUp(with: local) }

                    // The down commits once. The matching up must leave that edit unchanged.
                    #expect(counter.attempts == 1)
                    #expect(editor.string.utf16.elementsEqual(("[" + text + "]").utf16))
                    #expect(matches(text, at: 1, in: editor))
                }
            }
        }
    }
}
