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

    private func testEditor(in directory: URL, script: String) throws -> SmartEditor {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let helper = directory.appending(path: "helper")
        let weights = directory.appending(path: "fixture")
        try Data().write(to: weights)
        try Data(("#!/bin/sh\n" + script).utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        return SmartEditor(helper: helper, weights: weights)
    }

    @Test func cancellationStopsAnUnresponsiveHelper() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try testEditor(in: directory, script: """
            trap '' TERM
            : > "$1.ready"
            exec /bin/sleep 8
            """)
        let task = Task { try await editor.edit(EditRequest(text: "Fixture", language: .en)) }
        defer { task.cancel() }
        let marker = editor.weights.path + ".ready"
        let deadline = ContinuousClock.now + .seconds(4)
        while !FileManager.default.fileExists(atPath: marker), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: marker))
        let start = ContinuousClock.now
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(ContinuousClock.now - start < .seconds(4))
    }

    @Test func oversizedHelperOutputIsRejected() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let editor = try testEditor(in: directory, script: "printf '%024001d' 0")
        await #expect(throws: EditorError.limit) {
            try await editor.edit(EditRequest(text: "Fixture", language: .en, selection: "Selection"))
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
