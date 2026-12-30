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
        #expect(Formatting.apply(text, mode: .raw, entries: entries) == text)
    }

    @Test func dictionaryUsesLongestLiteralPhraseWithoutCascading() {
        let text = "ГИТ  ХАБ экшнс , гит хаб и GitHub. Си кеденс, searoom!"
        let result = Formatting.apply(text, mode: .clean, entries: entries)
        #expect(result == "GitHub Actions, GitHub и GitHub.com. Seacadence, searoom!")
    }

    @Test func dictionaryPreservesIdentifiersAndCode() {
        let text = "node_modules node.js node-module /node/node @node node@example.org node::node #node " +
            "https://example.org?q=node `node  node` (node)."
        let dictionary = [DictionaryEntry(spoken: "node", written: "Node")]
        let result = Formatting.apply(text, mode: .clean, entries: dictionary)
        #expect(result == text.replacingOccurrences(of: "(node)", with: "(Node)"))
    }

    @Test func metacharactersAreLiteralOnBothSides() {
        let dictionary = [
            DictionaryEntry(spoken: "C++", written: #"$1\path"#),
            DictionaryEntry(spoken: "a.b", written: "A.B")
        ]
        let result = Formatting.apply("C++ C+++ a.b axb", mode: .clean, entries: dictionary)
        #expect(result == #"$1\path C+++ A.B axb"#)
    }

    @Test func cleanPreservesNegationAndEmphasis() {
        let text = " Я я  не не говорил, что это очень очень важно ! \r\n\n  We we did not not.\t"
        let result = Formatting.apply(text, mode: .clean, entries: [])
        #expect(result == "Я не не говорил, что это очень очень важно!\n\nWe did not not.")
    }

    @Test func numbersNeedClearContextAndUnits() {
        let text = " Два километра за десять минут. Через двадцать пять минут.\n" +
            "Через п’ять хвилин. In two hours. Five kilograms. 11 километров. Один вопрос."
        let result = Formatting.apply(text, mode: .clean, entries: [])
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
