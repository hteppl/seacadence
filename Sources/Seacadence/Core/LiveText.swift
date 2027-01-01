import AppKit

enum InsertionTiming: String, CaseIterable, Codable, Sendable {
    case onRelease = "When finished"
    case live = "Live"
    case threeWords = "Every 3 words"

    func draft(from transcript: String) -> String {
        switch self {
        case .onRelease: return ""
        case .live: return transcript
        case .threeWords:
            // Keep the recognizer's spacing and paragraph breaks inside the draft.
            let words = transcript.split(whereSeparator: \.isWhitespace)
            let count = words.count - words.count % 3
            guard count > 0 else { return "" }
            return String(transcript[..<words[count - 1].endIndex])
        }
    }
}

/// AX ranges count UTF-16 code units. Never split a grapheme or treat two
/// canonically equivalent spellings with different offsets as the same prefix.
struct DraftChange {
    let range: NSRange
    let replacement: String

    init(start: Int, from previous: String, to next: String) {
        let before = previous.utf8
        let after = next.utf8
        var old = before.startIndex
        var new = after.startIndex
        while old < before.endIndex, new < after.endIndex, before[old] == after[new] {
            before.formIndex(after: &old)
            after.formIndex(after: &new)
        }
        // A shared byte prefix can stop inside a scalar, a combining
        // sequence or an emoji. Back up to a boundary in both strings.
        while old > before.startIndex && (old.samePosition(in: previous) == nil || new.samePosition(in: next) == nil) {
            before.formIndex(before: &old)
            after.formIndex(before: &new)
        }
        range = NSRange(location: start + old.utf16Offset(in: previous), length: previous[old...].utf16.count)
        replacement = String(next[new...])
    }
}

/// Read only the range occupied by this dictation. Never request AXValue
/// or replace the surrounding document, even in a plain text field.
@MainActor
struct TextRangeAccess {
    let canEdit: @MainActor (AXUIElement) -> Bool
    let read: @MainActor (AXUIElement, NSRange) -> String?
    let select: @MainActor (AXUIElement, NSRange) -> AXError

    static let system = TextRangeAccess(canEdit: { field in
        for key in [kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute] {
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(field, key as CFString, &writable) == .success,
                  writable.boolValue else { return false }
        }
        return true
    }, read: { field, range in
        guard let value = rangeValue(range) else { return nil }
        var result: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(
            field, kAXStringForRangeParameterizedAttribute as CFString, value, &result
        ) == .success, let text = result as? String { return text }
        if AXUIElementCopyParameterizedAttributeValue(
            field, kAXAttributedStringForRangeParameterizedAttribute as CFString, value, &result
        ) == .success, let text = result as? NSAttributedString { return text.string }
        // Some editors advertise range queries but return no value at the
        // end of an empty field. Always require real text for nonempty ranges.
        var attributes: CFArray?
        guard range.length == 0,
              AXUIElementCopyParameterizedAttributeNames(field, &attributes) == .success,
              let names = attributes as? [String],
              names.contains(kAXStringForRangeParameterizedAttribute)
                || names.contains(kAXAttributedStringForRangeParameterizedAttribute) else { return nil }
        return ""
    }, select: { field, range in
        guard let value = rangeValue(range) else { return .illegalArgument }
        return AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, value)
    })

    private static func rangeValue(_ range: NSRange) -> AXValue? {
        var range = CFRange(location: range.location, length: range.length)
        return AXValueCreate(.cfRange, &range)
    }
}
