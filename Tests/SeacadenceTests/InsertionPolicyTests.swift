import AppKit
import Testing
@testable import Seacadence

@MainActor
struct InsertionPolicyTests {
    private func target(_ id: String? = nil, role: String = kAXTextAreaRole,
                        traits: EditorTraits = EditorTraits()) -> TextInsertion.Target {
        .init(pid: 101, window: AXUIElementCreateApplication(102), field: AXUIElementCreateApplication(103),
              selection: NSRange(location: 1, length: 0), bundleIdentifier: id, role: role, traits: traits)
    }

    @Test func automaticRoutesByHostAndField() {
        for id in ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce", "com.jetbrains.intellij",
                   "com.jetbrains.intellij.ce", "com.jetbrains.WebStorm", "com.jetbrains.CLion",
                   "com.jetbrains.goland", "com.jetbrains.rider", "com.jetbrains.PhpStorm",
                   "com.google.android.studio", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders",
                   "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.apple.Terminal",
                   "com.googlecode.iterm2", "com.mitchellh.ghostty", "com.termius-dmg.mac", "dev.warp.Warp-Stable"] {
            let kind = target(id).kind
            #expect(kind == .terminal, "Expected terminal protections for \(id)")
            #expect(InsertionPlan.choose(for: "Привіт", kind: kind, method: .automatic) == .paste)
        }
        for id in ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.openai.codex",
                   "com.tdesktop.Telegram", "com.microsoft.edgemac"] {
            let kind = target(id).kind
            #expect(kind == .custom, "Expected Paste for \(id)")
            #expect(InsertionPlan.choose(for: "две\nстроки", kind: kind, method: .automatic) == .paste)
        }
        for id in ["com.apple.TextEdit", "com.apple.Notes", "com.jetbrainsfake.editor", "org.example.App"] {
            #expect(target(id).kind == .native)
        }
        #expect(target("com.jetbrains.intellij", role: kAXTextFieldRole).kind == .native)
        #expect(target("com.apple.Terminal", role: kAXTextFieldRole).kind == .terminal)
        #expect(target(role: "AXWebArea").kind == .custom)
        #expect(target(role: kAXGroupRole).kind == .custom)
        #expect(target(traits: .init(electron: true)).kind == .custom)
        #expect(InsertionPlan.choose(for: "тест", kind: .native, method: .automatic) == .direct(allowPaste: true))
    }

    @Test func recognizesEmbeddedEditorsWithoutBundleIdentifiers() {
        var traits = EditorTraits()
        traits.inspect(role: "AXWebArea", classes: [])
        #expect(target(traits: traits).kind == .custom)
        for name in ["ProseMirror", "ql-editor", "custom-web-input"] {
            var dom = EditorTraits()
            dom.inspect(role: kAXTextAreaRole, classes: [name])
            #expect(target(traits: dom).kind == .custom)
        }
        for name in ["monaco-editor", "CodeMirror", "cm-editor"] {
            var code = EditorTraits(electron: true)
            code.inspect(role: kAXGroupRole, classes: [name])
            #expect(target("com.microsoft.VSCode", traits: code).kind == .custom)
            code.inspect(role: kAXTextAreaRole, classes: ["xterm-helper-textarea"])
            #expect(target("com.microsoft.VSCode", traits: code).kind == .terminal)
            #expect(target(traits: code).kind == .terminal)
        }
    }

    @Test func allOverridesKeepSafetyChecks() {
        for method in InsertionMethod.allCases {
            for separator in ["\r", "\n", "\t", "\u{2028}", "\u{2029}", "\u{1B}", "\0", "\u{7F}"] {
                #expect(InsertionPlan.choose(for: "x" + separator + "y", kind: .terminal, method: method) == .copy)
            }
            for kind in [EditorKind.native, .custom, .terminal] {
                #expect(InsertionPlan.choose(for: "x\u{1B}y", kind: kind, method: method) == .copy)
                #expect(InsertionPlan.choose(for: " ", kind: kind, method: method) == .copy)
            }
        }
        #expect(InsertionPlan.choose(for: "test", kind: .terminal, method: .typing) == .copy)
        #expect(InsertionPlan.choose(for: "test", kind: .terminal, method: .direct) == .copy)
        #expect(InsertionPlan.choose(for: "текст", kind: .custom, method: .direct) == .direct(allowPaste: false))
        #expect(InsertionPlan.choose(for: "x\ny", kind: .custom, method: .typing) == .copy)
    }

    @Test func unicodePairIsExactAndNeverSplit() throws {
        for text in ["Привіт 👋", "e\u{301}", String(repeating: "🙂", count: 10)] {
            let (down, up) = try #require(UnicodeInput.events(for: text))
            #expect(down.type == .keyDown)
            #expect(up.type == .keyUp)
            #expect(down.flags.isEmpty && up.flags.isEmpty)
            let characters = try #require(NSEvent(cgEvent: down)?.characters)
            #expect(Array(characters.utf16) == Array(text.utf16))
            let released = try #require(NSEvent(cgEvent: up))
            #expect(released.characters?.isEmpty != false)
        }
        #expect(UnicodeInput.events(for: "a" + String(repeating: "🙂", count: 10)) == nil)
        #expect(UnicodeInput.events(for: "a\tb") == nil)
    }

    @Test func strictOverridesNeverCascadeOrLeakToClipboard() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target()
        let before = board.changeCount
        var attempted: [InsertionMethod] = []
        let insertion = TextInsertion(
            pasteboard: board, focusedTarget: { editor },
            writeSelection: { _, _ in attempted.append(.direct); return .attributeUnsupported },
            sendPaste: { _ in attempted.append(.paste); return false },
            sendTyping: { text, pid in
                #expect(text == "Код")
                #expect(pid == editor.pid)
                attempted.append(.typing)
                return false
            }
        )
        #expect(!insertion.insert("Код", into: editor, method: .direct))
        #expect(!insertion.insert("Код", into: editor, method: .typing))
        #expect(!insertion.insert("Код", into: target("test.other"), method: .typing))
        #expect(!insertion.insert(String(repeating: "x", count: 21), into: editor, method: .typing))
        #expect(attempted == [.direct, .typing])
        #expect(board.changeCount == before)
        #expect(!insertion.insert("Код", into: editor, method: .paste))
        #expect(attempted == [.direct, .typing, .paste])
    }

    @Test func delayedReaderGetsDictationThenOriginalReturns() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setString("Before", forType: .string))
        let editor = target(traits: .init(electron: true))
        let insertion = TextInsertion(pasteboard: board, focusedTarget: { editor },
                                      writeSelection: { _, _ in Issue.record("Unexpected AX write"); return .failure },
                                      sendPaste: { _ in true })
        let sent = insertion.insert("Запізнення", into: editor) { Issue.record("Unexpected timeout") }
        try #require(sent)
        let temporary = board.changeCount
        try await Task.sleep(for: .milliseconds(550))
        #expect(board.string(forType: .string) == "Запізнення")
        for _ in 0..<100 where board.changeCount == temporary { try await Task.sleep(for: .milliseconds(10)) }
        #expect(board.string(forType: .string) == "Before")
    }

    @Test func doesNotOverwriteNewCopyAfterEarlyReader() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let editor = target("com.apple.Safari")
        let insertion = TextInsertion(pasteboard: board, focusedTarget: { editor }, sendPaste: { _ in true })
        try #require(insertion.insert("Text", into: editor))
        try #require(board.string(forType: .string) == "Text")

        // Simulate an external copy before the scheduled restore can run.
        board.clearContents()
        try #require(board.setString("Other", forType: .string))
        let change = board.changeCount
        insertion.restoreClipboardIfNeeded()
        #expect(board.changeCount == change)
        #expect(board.string(forType: .string) == "Other")
    }
}
