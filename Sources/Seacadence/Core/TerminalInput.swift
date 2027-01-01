import AppKit

/// JetBrains exposes the terminal display as an editable AXTextArea. Writing
/// AXSelectedText there can change only the display, leaving the prompt empty.
/// Use the IDE's Paste action and keep at most one unread fragment in flight.
@MainActor
final class TerminalInput {
    typealias Target = TextInsertion.Target
    typealias Paste = @MainActor (String, Target, @escaping @MainActor (Bool) -> Void) -> Bool

    private let original: Target
    private let focus: @MainActor () -> Target?
    private let read: @MainActor (AXUIElement, NSRange) -> String?
    private let paste: Paste
    private let erase: @MainActor (pid_t) -> Bool
    private var sent = ""
    private var requested = ""
    private var continuedDraft: String?
    private var earlierHypothesis = ""
    private var previousHypothesis = ""
    private var waiting = false
    private var pendingPaste: UUID?
    private var verified = false
    private var expectedCaret: Int?
    private var protectedPrefix = 0
    private var missingEcho = false
    private var stopped = false
    private(set) var issue: String?
    private var rewriting = false
    private var finishing: (@MainActor (Bool) -> Void)?
    private var echo: Task<Void, Never>?
    var canRevise: Bool { verified && !stopped && sent.utf16.count > protectedPrefix }

    init(target: Target, focus: @escaping @MainActor () -> Target?,
         read: @escaping @MainActor (AXUIElement, NSRange) -> String?,
         paste: @escaping Paste, erase: @escaping @MainActor (pid_t) -> Bool) {
        original = target
        self.focus = focus
        self.read = read
        self.paste = paste
        self.erase = erase
    }

    private func destination() -> Target? {
        guard !stopped, let actual = focus(), (actual.selection?.length ?? 0) == 0 else { return nil }
        var target = original
        target.selection = actual.selection
        return actual == target ? actual : nil
    }

    func selectionChanged() {
        // A terminal exposes its entire screen. Output above the prompt moves
        // the AX offset even while the user is still dictating in the same field.
        // Real keystrokes and clicks are handled separately by the event tap.
        guard !waiting, !stopped else { return }
        if destination() == nil { stop() }
    }

    // The last word of a streaming hypothesis can change completely on the
    // next pass. Once pasted into a screen-only prompt it cannot be taken back.
    // Release committed words immediately and compare the rest as whole words.
    func updatePartial(_ text: String, committed: String) {
        guard !stopped, finishing == nil else { return }
        let previous = previousHypothesis
        let earlier = earlierHypothesis
        earlierHypothesis = previous
        previousHypothesis = text
        let fixed = text.hasPrefix(committed) ? committed : ""
        var end = text.index(text.startIndex, offsetBy: fixed.count)
        if previous.hasPrefix(fixed) {
            let before = previous.dropFirst(fixed.count).split(whereSeparator: \.isWhitespace)
            let after = text[end...].split(whereSeparator: \.isWhitespace)
            for (old, word) in zip(before, after) {
                if old != word {
                    if Self.stem(old) == Self.stem(word) { end = word.endIndex }
                    break
                }
                end = word.endIndex
                // A tentative full stop can become a comma and change the
                // next word's case. Wait for the recognizer's sentence commit.
                if let last = word.last, ".!?…".contains(last) { break }
                // Allow one more revision for a comma before committing it.
                if word.last == ",", !earlier.hasPrefix(text[..<end]) { break }
            }
        }
        // Even a readable terminal must echo each Backspace separately. A
        // shorter stable prefix is not a request to erase the remaining words.
        let settled = Self.stem(text[..<end])
        guard !settled.isEmpty, waiting || !sent.utf8.starts(with: settled.utf8) else { return }
        update(String(settled))
    }

    private static func stem(_ word: Substring) -> Substring {
        var stem = word
        while let last = stem.last, ".,!?…;:".contains(last) { stem.removeLast() }
        return stem
    }

    func update(_ text: String, smart: Bool = false) {
        guard finishing == nil, !stopped, !text.isEmpty else { return }
        // TinyASR often ends every partial with a provisional period.
        let preview = String(Self.stem(text[...]))
        guard InsertionPlan.choose(for: preview, kind: .terminal, method: .paste) == .paste else { return }
        rewriting = smart
        requested = preview
        flush()
    }

    func finish(_ text: String, smart: Bool = false, completion: @escaping @MainActor (Bool) -> Void) {
        guard !stopped else { completion(false); return }
        rewriting = smart
        requested = text
        finishing = completion
        flush()
    }

    func stop(_ message: String = "Input focus changed") {
        guard !stopped else { return }
        issue = message
        complete(false)
    }

    private func complete(_ success: Bool) {
        stopped = true
        echo?.cancel()
        echo = nil
        let callback = finishing
        finishing = nil
        callback?(success)
    }

    private func flush() {
        guard !waiting, !stopped else { return }
        guard let target = destination() else { return stop() }
        guard InsertionPlan.choose(for: requested, kind: .terminal, method: .paste) == .paste else {
            return stop("Unsafe for terminal input")
        }
        let editable = confirmedSuffix(in: target)
        if !sent.isEmpty {
            if editable != nil { verified = true }
            else if verified { return stop("Terminal draft changed") }
            if target.selection?.location != expectedCaret {
                // Output may have scrolled or the IDE may have placed the caret
                // next to identical older text. Only later additions are safe to erase.
                protectedPrefix = sent.utf16.count
            }
        }
        if sent.utf8.elementsEqual(requested.utf8) {
            if finishing != nil {
                if missingEcho && !verified { stop("Check terminal input") }
                else { complete(true) }
            }
            return
        }
        let change = DraftChange(start: 0, from: sent, to: requested)
        if change.range.length > 0, change.range.location >= protectedPrefix,
           let editable, change.range.length <= editable, canErase(change) {
            eraseOne(in: target)
            return
        }

        // Some terminals report no caret, or only a fixed screen cursor.
        // Keep appending new words there without guessing how much to delete.
        let addition: String
        if change.range.length == 0 {
            addition = change.replacement
            continuedDraft = nil
        } else if !rewriting, continuedDraft != requested {
            addition = newWords()
            if !addition.isEmpty { continuedDraft = requested }
        } else {
            addition = ""
        }
        guard !addition.isEmpty else {
            if finishing != nil {
                stop(continuedDraft == requested ? "Review earlier words" : "Can’t revise terminal draft")
            }
            return
        }
        guard InsertionPlan.choose(for: addition, kind: .terminal, method: .paste) == .paste else {
            return stop("Unsafe for terminal input")
        }
        waiting = true
        let id = UUID()
        pendingPaste = id
        let posted = paste(addition, target) { [weak self] consumed in
            guard let self, !self.stopped, self.pendingPaste == id else { return }
            self.pendingPaste = nil
            guard consumed else { return self.stop("Paste wasn’t confirmed") }
            self.sent += addition
            if let caret = target.selection?.location, caret <= Int.max - addition.utf16.count {
                self.expectedCaret = caret + addition.utf16.count
            } else {
                self.expectedCaret = nil
            }
            self.awaitPasteEcho(from: target)
        }
        if !posted { stop("Paste unavailable") }
    }

    // The clipboard can be read long before the IDE has repainted the prompt.
    // Coalesce updates while waiting. Never resend a paste on a timeout.
    private func awaitPasteEcho(from before: Target) {
        guard let after = destination() else { return stop() }
        if (!verified && after.selection == nil) || pasteAppeared(from: before, in: after) {
            return resume()
        }
        echo = Task { [weak self] in
            for _ in 0..<12 {
                try? await Task.sleep(for: .milliseconds(25))
                guard !Task.isCancelled, let self, !self.stopped else { return }
                guard let after = self.destination() else { return self.stop() }
                if self.pasteAppeared(from: before, in: after) { return self.resume() }
            }
            guard let self else { return }
            if self.verified { return self.stop("Paste wasn’t confirmed") }
            // A clipboard manager could have read the item. On a stationary
            // cursor keep appending, but don't report a confirmed insertion.
            self.missingEcho = true
            self.resume()
        }
    }

    private func pasteAppeared(from before: Target, in after: Target) -> Bool {
        // While the caret is still at the old location, reading the new
        // length would include text that precedes this dictation.
        guard after.selection != before.selection else { return false }
        return !verified || confirmedSuffix(in: after) != nil
    }

    private func resume() {
        waiting = false
        echo = nil
        flush()
    }

    private func newWords() -> String {
        let before = sent.split(whereSeparator: \.isWhitespace)
        let after = requested.split(whereSeparator: \.isWhitespace)
        guard let last = before.last, !Self.stem(last).isEmpty, !after.isEmpty else { return "" }
        // A re-decode can add or drop a word earlier in the sentence. Find
        // where the visible ending now occurs instead of cutting by word count.
        // Only accept a shifted boundary when several whole words agree.
        let context = before.suffix(8).reversed().map { Self.stem($0).lowercased() }
        let words = after.map { Self.stem($0).lowercased() }
        var best = 0
        var boundary: Int?
        let expected = before.count - 1
        for index in after.indices where abs(index - expected) <= 2 && words[index] == context[0] {
            var length = 1
            while length < context.count, length <= index, words[index - length] == context[length] {
                length += 1
            }
            guard index == expected || context.prefix(length).contains(where: { !$0.isEmpty && $0 != context[0] }) else {
                continue
            }
            if length > best {
                best = length
                boundary = index
            } else if length == best {
                boundary = nil // repeated words, no unique continuation
            }
        }
        guard let boundary else { return "" }
        let word = after[boundary]
        let start = word.hasPrefix(last) ? word.dropFirst(last.count).startIndex : word.endIndex
        return String(requested[start...])
    }

    /// Anchor to the current caret, not an absolute position in the screen buffer.
    /// Never issue a line kill, Return or a burst of deletes.
    private func confirmedSuffix(in target: Target) -> Int? {
        guard !sent.isEmpty, let caret = target.selection?.location, caret > 0, caret < NSNotFound,
              verified || target.selection != original.selection else { return nil }
        // A TUI can discard the start of a long prompt when the screen scrolls.
        // Never need more than the maximum edit, and never retry a mismatch
        // with a shorter match. Only a genuinely unavailable range may shrink.
        let total = sent.utf16.count
        var count = min(total, caret, 120)
        guard count == total || count >= 16 else { return nil }
        var value = read(target.field, NSRange(location: caret - count, length: count))
        while value == nil && count > 32 {
            count = max(32, count / 2)
            value = read(target.field, NSRange(location: caret - count, length: count))
        }
        guard let visible = value else { return nil }
        if visible.utf16.elementsEqual(sent.utf16.suffix(count)) { return count }

        // A terminal can wrap the prompt, inserting line breaks and padding
        // that are not in the input. Check every visible token, but allow
        // Backspace only inside the exact contiguous suffix on the last row.
        guard verified, visible.contains(where: \.isNewline),
              let row = visible.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).last else { return nil }
        let tail = row.drop(while: \.isWhitespace)
        guard !tail.isEmpty, sent.utf8.suffix(tail.utf8.count).elementsEqual(tail.utf8) else { return nil }
        let letters = visible.filter { !$0.isWhitespace }
        let expected = sent.filter { !$0.isWhitespace }
        guard letters.count >= 8, expected.hasSuffix(letters) else { return nil }
        // Leave the first character in place so the cursor cannot cross a wrap.
        return max(0, tail.utf16.count - 1)
    }

    private func canErase(_ change: DraftChange) -> Bool {
        let limit = rewriting || finishing != nil ? 120 : 32
        guard change.range.length <= limit, let range = Range(change.range, in: sent) else { return false }
        return sent[range].allSatisfy { $0.utf16.count == 1 && $0.unicodeScalars.count == 1 }
    }

    private func eraseOne(in target: Target) {
        waiting = true
        guard let position = target.selection?.location, position > 0,
              destination() == target, erase(target.pid) else { return stop() }
        echo = Task { [weak self] in
            // Wait for the terminal to echo this one key before another edit.
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(12))
                guard !Task.isCancelled, let self, !self.stopped else { return }
                guard let after = self.destination(), let caret = after.selection else { break }
                if caret.location == position { continue }
                guard caret.location == position - 1 else { break }
                self.sent.removeLast()
                self.expectedCaret = caret.location
                self.resume()
                return
            }
            self?.stop("Can’t verify terminal edit")
        }
    }
}
