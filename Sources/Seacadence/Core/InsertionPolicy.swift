import AppKit

enum InsertionMethod: String, Codable, CaseIterable, Sendable {
    case automatic = "Automatic"
    case direct = "Direct"
    case paste = "Paste"
    case typing = "Typing"
}

/// Captured from structural Accessibility attributes only. Do not look at the
/// window title, selected text or contents of a document to classify the editor.
struct EditorTraits: Equatable, Sendable {
    var web = false
    var electron = false
    var terminal = false
    var codeEditor = false

    mutating func inspect(role: String?, classes: [String]) {
        if role == "AXWebArea" || !classes.isEmpty { web = true }
        for name in classes {
            switch name.lowercased() {
            case "xterm", "xterm-helper-textarea", "xterm-screen", "xterm-accessibility":
                terminal = true
            case "monaco-editor", "codemirror", "cm-editor":
                codeEditor = true
            default: break
            }
        }
    }
}

enum EditorKind: Equatable, Sendable {
    case native, custom, terminal

    private static let terminalHosts: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "org.wezfurlong.wezterm", "dev.warp.warp-stable", "com.termius-dmg.mac",
        "com.termius.mac", "org.tabby"
    ]

    // Only use process-wide hints for hosts with non-native editing behavior.
    // A web view embedded in any other app is detected from its ancestors.
    private static let customEditors: Set<String> = [
        "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "org.chromium.chromium",
        "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.browser", "company.thebrowser.browser",
        "com.openai.codex", "com.tdesktop.telegram"
    ]

    static func isJetBrains(_ bundleID: String?) -> Bool {
        let id = bundleID?.lowercased() ?? ""
        return id.hasPrefix("com.jetbrains.") || id.hasPrefix("org.jetbrains.")
            || id == "com.google.android.studio" || id.hasPrefix("com.google.android.studio.")
    }

    static func classify(bundleID: String?, role: String?, traits: EditorTraits) -> Self {
        let id = bundleID?.lowercased() ?? ""
        if traits.terminal || terminalHosts.contains(id) { return .terminal }
        if traits.codeEditor { return .custom }
        let jetBrains = isJetBrains(id)
        let codeHost = id == "com.microsoft.vscode" || id == "com.microsoft.vscodeinsiders"
            || id.hasPrefix("com.microsoft.vscode.")
            || id == "com.todesktop.230313mzl4w4u92" || id == "com.cursor.cursor"
            || id == "com.vscodium" || id == "com.exafunction.windsurf"
        // A terminal and a code editor can both be reported as a single writable
        // text area. Prefer the normal Paste action over editing the screen buffer.
        if (jetBrains || codeHost) && (role == kAXTextAreaRole || role == kAXGroupRole || role == "AXWebArea") {
            return .terminal
        }
        if traits.web || traits.electron || role == "AXWebArea" || role == kAXGroupRole
            || customEditors.contains(id) || codeHost {
            return .custom
        }
        return .native
    }
}

enum InsertionPlan: Equatable, Sendable {
    case direct(allowPaste: Bool), paste, typing, copy

    static func choose(for text: String, kind: EditorKind, method: InsertionMethod) -> Self {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .copy }
        var unsafe = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" || scalar == "\r" || scalar == "\t" || scalar == "\u{2028}" || scalar == "\u{2029}" {
                unsafe = true
            } else if scalar.properties.generalCategory == .control {
                return .copy
            }
        }
        // Never allow an override to turn a line break into a terminal command.
        if kind == .terminal && unsafe { return .copy }
        switch method {
        case .automatic:
            return kind == .native ? .direct(allowPaste: true) : .paste
        case .direct:
            return kind == .terminal ? .copy : .direct(allowPaste: false)
        case .paste:
            return .paste
        case .typing:
            return !unsafe && text.utf16.count <= UnicodeInput.limit && kind != .terminal ? .typing : .copy
        }
    }
}

enum UnicodeInput {
    // Limit typing to a single key pair. A stream of events can spill into a
    // different field, and receivers may truncate long strings on a single key.
    static let limit = 20
    // Code 0 is the physical A key. AppKit derives keyUp.characters from
    // the layout even with a Unicode payload. Use an unmapped key instead.
    static let virtualKey: CGKeyCode = 0xff

    static func events(for text: String) -> (CGEvent, CGEvent)? {
        guard InsertionPlan.choose(for: text, kind: .native, method: .typing) == .typing,
              let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: virtualKey, keyDown: false)
        else { return nil }
        let units = Array(text.utf16)
        down.flags = []
        up.flags = []
        down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
        return (down, up)
    }

    static func post(_ text: String, to pid: pid_t) -> Bool {
        guard CGPreflightPostEventAccess(), let (down, up) = events(for: text) else { return false }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}
