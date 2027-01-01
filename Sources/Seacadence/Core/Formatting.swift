import Foundation

enum FormattingMode: String, CaseIterable, Codable, Sendable {
    case raw, clean, smart
}

struct DictionaryEntry: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var spoken: String
    var written: String
}

/// A snapshot of one dictation's rules. A new profile or dictionary takes
/// effect on the next recording, never in the middle of a sequence of drafts.
struct Formatting: Sendable {
    private let replacements: [String: String]
    private let regex: NSRegularExpression

    static func hints(_ entries: [DictionaryEntry]) -> [String] {
        var seen = Set<String>()
        var hints: [String] = []
        for entry in entries {
            let term = singleLine(entry.written)
            guard !term.isEmpty, seen.insert(key(term)).inserted else { continue }
            hints.append(term)
            if hints.count == 32 { break }
        }
        return hints
    }

    init(entries: [DictionaryEntry]) {
        var replacements: [String: String] = [:]
        for entry in entries {
            let phrase = Self.key(Self.singleLine(entry.spoken))
            let term = entry.written.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty, !term.isEmpty, replacements[phrase] == nil else { continue }
            replacements[phrase] = term
        }

        // Match the longest phrase first. Never run another rule over the user's output.
        let phrases = replacements.keys.sorted { $0.utf16.count > $1.utf16.count }.map { phrase in
            phrase.components(separatedBy: " ").map(NSRegularExpression.escapedPattern)
                .joined(separator: #"\h+"#)
        }
        self.replacements = replacements
        if phrases.isEmpty {
            regex = Self.protected
        } else {
            let pattern = Self.protected.pattern + "|" + Self.left + "(" + phrases.joined(separator: "|") + ")" + Self.right
            regex = (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)) ?? Self.protected
        }
    }

    func clean(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        let source = text as NSString
        var output = ""
        var start = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            output += Self.cleanProse(source.substring(with: NSRange(location: start, length: match.range.location - start)))
            let original = source.substring(with: match.range)
            if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
                output += replacements[Self.key(Self.singleLine(original))] ?? original
            } else {
                output += original
            }
            start = NSMaxRange(match.range)
        }
        output += Self.cleanProse(source.substring(from: start))
        return output
    }

    private static func key(_ string: String) -> String {
        string.folding(options: .caseInsensitive, locale: nil)
    }

    private static func singleLine(_ string: String) -> String {
        string.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // An ordinary word boundary would also match inside foo.bar, X-code and paths.
    private static let left = #"(?<![\w./\\@+#$'’\-])(?<!::)"#
    private static let right = #"(?![\w/\\@+#$'’\-]|\.\w|::)"#
    private static let protected = try! NSRegularExpression(
        pattern: #"`[^`]*`|(?:\b[a-z][a-z0-9+.-]*://|\bwww\.)\S+"#, options: .caseInsensitive
    )

    private static func cleanProse(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        let spaced = text
            .replacingOccurrences(of: #"\h+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #" *\r?\n *"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #" (?=[,.;:!?…](?!\w))"#, with: "", options: .regularExpression)
        // Only collapse repeated function words. Repeating a negation can change the meaning.
        let deduplicated = spaced.replacingOccurrences(
            of: #"(?i)"# + left + #"(я|мы|вы|ми|ви|вони|i|we|the)(?: \1)+"# + right,
            with: "$1", options: .regularExpression
        )
        return normalizeAmounts(deduplicated)
    }

    private static let counts: [String: String] = [
        "ноль": "0", "нуль": "0", "один": "1", "одна": "1", "одну": "1", "два": "2",
        "две": "2", "дві": "2", "три": "3", "четыре": "4", "чотири": "4", "пять": "5",
        "п'ять": "5", "п’ять": "5", "шесть": "6", "шість": "6", "семь": "7", "сім": "7",
        "восемь": "8", "вісім": "8", "девять": "9", "дев'ять": "9", "дев’ять": "9", "десять": "10",
        "zero": "0", "one": "1", "two": "2", "three": "3", "four": "4", "five": "5", "six": "6",
        "seven": "7", "eight": "8", "nine": "9", "ten": "10"
    ]
    private static let timeUnits: Set<String> = [
        "секунда", "секунду", "секунды", "секунди", "секунд", "минута", "минуту", "минуты", "минут",
        "час", "часа", "часов", "хвилина", "хвилину", "хвилини", "хвилин", "година", "годину",
        "години", "годин", "second", "seconds", "minute", "minutes", "hour", "hours"
    ]
    private static let abbreviations = [
        "килограмм": "кг", "килограмма": "кг", "килограммов": "кг", "кілограм": "кг",
        "кілограми": "кг", "кілограмів": "кг", "kilogram": "kg", "kilograms": "kg",
        "километр": "км", "километра": "км", "километров": "км", "кілометр": "км",
        "кілометри": "км", "кілометрів": "км", "kilometer": "km", "kilometers": "km"
    ]

    // Only expand a spoken count at the start of a clause or after a preposition.
    // In particular, "двадцать пять минут" must never become "двадцать 5 минут".
    private static let amount = try! NSRegularExpression(
        pattern: #"(?im)"# + left + #"((?:^|(?<=[.,:!?] )|(?<=\b(?:через|за|на|in|for) ))(?:"# +
            counts.keys.joined(separator: "|") + #")|[0-9]+) (\w+)"# + right
    )

    private static func normalizeAmounts(_ text: String) -> String {
        let source = text as NSString
        let result = NSMutableString(string: text)
        for match in amount.matches(in: text, range: NSRange(location: 0, length: source.length)).reversed() {
            let number = source.substring(with: match.range(at: 1))
            let unit = source.substring(with: match.range(at: 2))
            let abbreviation = abbreviations[unit.lowercased()]
            guard abbreviation != nil || timeUnits.contains(unit.lowercased()) else { continue }
            result.replaceCharacters(in: match.range, with: (counts[number.lowercased()] ?? number) + " " + (abbreviation ?? unit))
        }
        return result as String
    }
}
