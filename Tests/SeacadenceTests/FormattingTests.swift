import Foundation
import Testing
@testable import Seacadence

struct FormattingTests {
    private let entries = [
        DictionaryEntry(spoken: "гит хаб", written: "GitHub"),
        DictionaryEntry(spoken: "гит хаб экшнс", written: "GitHub Actions"),
        DictionaryEntry(spoken: "github", written: "GitHub.com"),
        DictionaryEntry(spoken: "си кеденс", written: "Seacadence"),
        DictionaryEntry(spoken: "", written: "Searoom")
    ]

    @Test func rawIsVerbatim() {
        let text = "  СИ КЕДЕНС  я я через десять минут .\n"
        #expect(Preferences(mode: .raw, entries: entries).formatted(text, language: .ru).text == text)
    }

    @Test func committedRulesAndRevisionsStayLocalToTheRecording() {
        var preferences = Preferences(entries: entries, insertionTiming: .live)
        var first = DraftFormatter(preferences)
        preferences.entries = [.init(spoken: "гит хаб", written: "github.com")]
        var second = DraftFormatter(preferences)
        func check(_ event: RecognitionUpdate, _ draft: String, _ prefix: String) {
            guard case .draft(let actual, .ru, let committed) = event else {
                Issue.record("Expected a Russian draft")
                return
            }
            #expect(actual == draft)
            #expect(committed == prefix)
        }
        let phrase = "гит хаб"
        check(first.update(phrase, language: .ru, committed: phrase), "GitHub", "GitHub")
        check(first.update(phrase + " экшнс", language: .ru, committed: phrase), "GitHub Actions", "GitHub")
        check(second.update(phrase, language: .ru, committed: phrase), "github.com", "github.com")
        check(first.update("си кеденс", language: .ru, committed: ""), "Seacadence", "")
    }

    @Test func groupBeforeReplacingSpokenTerms() {
        var formatter = DraftFormatter(Preferences(entries: entries, insertionTiming: .threeWords))
        let update = formatter.update("Проверь гит хаб экшнс", language: .ru, committed: "Проверь гит")
        guard case .draft(let actual, _, let committed) = update else {
            Issue.record("Expected a grouped draft")
            return
        }
        #expect(actual == "Проверь GitHub" && committed == "")
    }

    @Test func dictionaryUsesLongestLiteralPhraseWithoutCascading() {
        let text = "ГИТ  ХАБ экшнс , гит хаб и GitHub. Си кеденс, searoom!"
        let result = Formatting(entries: entries).clean(text)
        #expect(result == "GitHub Actions, GitHub и GitHub.com. Seacadence, searoom!")
    }

    @Test func dictionaryPreservesIdentifiersAndCode() {
        let text = "node_modules node.js node-module /node/node @node node@example.org node::node #node " +
            "https://example.org?q=node `node  node` (node)."
        let dictionary = [DictionaryEntry(spoken: "node", written: "Node")]
        let result = Formatting(entries: dictionary).clean(text)
        #expect(result == text.replacingOccurrences(of: "(node)", with: "(Node)"))
    }

    @Test func metacharactersAreLiteralOnBothSides() {
        let dictionary = [
            DictionaryEntry(spoken: "C++", written: #"$1\path"#),
            DictionaryEntry(spoken: "a.b", written: "A.B")
        ]
        let result = Formatting(entries: dictionary).clean("C++ C+++ a.b axb")
        #expect(result == #"$1\path C+++ A.B axb"#)
    }

    @Test func cleanPreservesNegationAndEmphasis() {
        let text = " Я я  не не говорил, что это очень очень важно ! \r\n\n  We we did not not.\t"
        let result = Formatting(entries: []).clean(text)
        #expect(result == "Я не не говорил, что это очень очень важно!\n\nWe did not not.")
    }

    @Test func numbersNeedClearContextAndUnits() {
        let text = " Два километра за десять минут. Через двадцать пять минут.\n" +
            "Через п’ять хвилин. In two hours. Five kilograms. 11 километров. Один вопрос."
        let result = Formatting(entries: []).clean(text)
        #expect(result == "2 км за 10 минут. Через двадцать пять минут.\n" +
            "Через 5 хвилин. In 2 hours. 5 kg. 11 км. Один вопрос.")
    }

    @Test func hintsPreserveOrderAndDeduplicateBeforeLimit() {
        let dictionary = entries + [
            DictionaryEntry(spoken: "", written: " github  actions "),
            DictionaryEntry(spoken: "ignore", written: "  \t\n")
        ] + (1...35).map { DictionaryEntry(spoken: "", written: "term \($0)") }
        let hints = Formatting.hints(dictionary)
        #expect(hints.count == 32)
        #expect(Array(hints.prefix(5)) == entries.map(\.written))
        #expect(hints.last == "term 27")
    }
}
