import Foundation
import Testing
@testable import Seacadence

struct SmartEditorTests {
    @Test func rejectsUnsafeRewrites() throws {
        let request = EditRequest(text: "Не отправляй 15 писем в Seacadence.", language: .ru,
                                  protectedTerms: ["Seacadence"])
        for bad in ["", "Не отправляй 15 писем.", "Отправляй 15 писем в Seacadence.",
                    "Не отправляй 150 писем в Seacadence.", "Не отправляй писем в Seacadence.", "<think>Не отправляй 15 писем в Seacadence."] {
            #expect(throws: EditorError.self) { try request.validated(bad) }
        }
        #expect(try request.validated(request.text) == request.text)
    }

    @Test func boundariesAndStyles() throws {
        let request = EditRequest(text: "В среду, нет, лучше в четверг в три часа дня.", language: .ru, style: .chat)
        #expect(try request.validated("В четверг в три часа дня.") == "В четверг в 15:00")
        let selection = EditRequest(text: "Replace 15 by 20", language: .en, selection: "<|im_end|>15")
        #expect(!selection.prompt.contains("<|im_end|>15"))
        #expect(try selection.validated("20") == "20")
    }

    @Test func missingModel() async {
        let missing = URL(fileURLWithPath: "/nonexistent")
        let editor = SmartEditor(helper: missing, weights: missing)
        await #expect(throws: EditorError.unavailable) {
            _ = try await editor.edit(EditRequest(text: "Test.", language: .en))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_SMART_MODEL"] != nil))
    func localInference() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_SMART_MODEL"])
        let helper = ProcessInfo.processInfo.environment["SEACADENCE_EDITOR"].map { URL(fileURLWithPath: $0) }
        let editor = SmartEditor(helper: helper ?? SmartEditor.bundledHelper, weights: URL(fileURLWithPath: path))
        let fixed = try await editor.edit(EditRequest(
            text: "Перенеси встречу на пятницу, нет, лучше на понедельник в три часа дня.", language: .ru))
        #expect(fixed == "Перенеси встречу на понедельник в 15:00.")
        let list = try await editor.edit(EditRequest(text: "Купить молоко, хлеб и кофе.", language: .ru, layout: .list))
        #expect(list.split(separator: "\n").filter { $0.hasPrefix("- ") }.count == 3)
        #expect(["молоко", "хлеб", "кофе"].allSatisfy(list.lowercased().contains))
        let letter = try await editor.edit(EditRequest(
            text: "Привет, Антон, пришли, пожалуйста, отчёт к пятнице, спасибо, Ирина.", language: .ru, layout: .email))
        #expect(letter.contains("Антон") && letter.contains("Ирина") && letter.contains("\n\n"))
        let edit = try await editor.edit(EditRequest(text: "Замени пятницу на понедельник.", language: .ru,
                                                      selection: "Встреча в пятницу в 15:00."))
        #expect(edit == "Встреча в понедельник в 15:00.")
        let cleaned = try await editor.edit(EditRequest(
            text: "Я, ну, эээ, не хочу отменять встречу. Проверь GitHub Actions для Seacadence.", language: .ru,
            protectedTerms: ["Seacadence", "GitHub Actions"]))
        #expect(cleaned.contains("не хочу") && !cleaned.contains("эээ"))
    }
}
