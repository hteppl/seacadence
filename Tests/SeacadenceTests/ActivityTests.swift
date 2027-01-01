import Foundation
import Testing
@testable import Seacadence

@MainActor
struct ActivityTests {
    private func isolated(_ test: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try test(directory)
    }

    private func savedData(in directory: URL) throws -> String {
        try String(contentsOf: directory.appendingPathComponent("activity.json"), encoding: .utf8)
    }

    @Test func defaultStoresOnlyTotals() throws {
        try isolated { directory in
            let store = ActivityStore(directory: directory)
            #expect(!store.historyEnabled)
            store.record(text: "Проверь — GitHub Actions", duration: 2, language: .ru, application: "TextEdit")
            #expect(store.failure == nil)
            #expect(store.entries.isEmpty)
            let json = try savedData(in: directory)
            #expect(!json.contains("GitHub"))
            #expect(!json.contains("TextEdit"))
            #expect(!json.contains("history"))
            let loaded = ActivityStore(directory: directory)
            #expect(loaded.today == ActivityStore.Totals(dictations: 1, words: 3, duration: 2))
            #expect(loaded.today.wordsPerMinute == 90)
            #expect(loaded.today.timeSaved == 2.5)
            #expect(!loaded.historyEnabled)
        }
    }

    @Test func activityReplacesOlderFilesWithOwnerOnlyPermissions() throws {
        try isolated { directory in
            let file = directory.appendingPathComponent("activity.json")
            let store = ActivityStore(directory: directory)
            store.setHistoryEnabled(true)
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
            store.record(text: "Private", duration: 1, language: .en, application: nil)
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            #expect(attributes[.posixPermissions] as? Int == 0o600)
            #expect(ActivityStore(directory: directory).entries.map(\.text) == ["Private"])
            store.setHistoryEnabled(false)
            #expect(try !savedData(in: directory).contains("Private"))
            #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["activity.json"])
        }
    }

    @Test func backgroundSearchPreservesOrderAndDiscardsCancelledResults() async {
        let entries = (0..<2_000).map { index in
            ActivityStore.Entry(id: UUID(), date: .now, text: index == 0 ? "Заметки" : "Текст",
                                language: .ru, application: index == 1_999 ? "Заметки" : nil)
        }
        let matches = await Task.detached { ActivityStore.matching(" ЗАМЕТКИ ", in: entries) }.value
        #expect(matches.map(\.id) == [entries[0].id, entries[1_999].id])
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return ActivityStore.matching("Текст", in: entries)
        }.value
        #expect(cancelled.isEmpty)
    }

    @Test func skipsSilenceAndInvalidDurations() throws {
        try isolated { directory in
            let store = ActivityStore(directory: directory)
            store.setHistoryEnabled(true)
            store.record(text: " \n… ", duration: 1, language: .uk, application: nil)
            store.record(text: "Invalid", duration: .nan, language: .en, application: nil)
            store.record(text: "Invalid", duration: -1, language: .en, application: nil)
            #expect(store.entries.isEmpty)
            #expect(store.today.wordsPerMinute == nil)
            store.record(text: "Slow", duration: 3, language: .en, application: nil)
            #expect(store.today.timeSaved == 0)
        }
    }

    @Test func speechRateUsesTheOriginalPhraseAndSavingsUseFinalText() throws {
        try isolated { directory in
            let store = ActivityStore(directory: directory)
            store.setHistoryEnabled(true)
            let signature = "Best regards,\nThe Seacadence team"
            store.record(text: signature, duration: 2, language: .en, application: nil, spoken: "signature")
            #expect(store.today.words == 5)
            #expect(store.today.wordsPerMinute == 30)
            #expect(store.today.timeSaved == 5.5)
            #expect(store.entries.map(\.text) == [signature])
            let json = try savedData(in: directory)
            #expect(!json.contains("signature"))
            store.record(text: "Hello", duration: 1, language: .en, application: nil)
            let loaded = ActivityStore(directory: directory)
            #expect(loaded.allTime.spokenWords == 2)
            #expect(loaded.allTime.wordsPerMinute == 40)
            #expect(loaded.allTime.words == 6)
        }
    }

    @Test func emojiOnlyExpansionsAreSavedWithoutInventingWrittenWords() throws {
        try isolated { directory in
            let store = ActivityStore(directory: directory)
            store.setHistoryEnabled(true)
            store.record(text: "👍", duration: 1, language: .ru, application: nil, spoken: "согласен")
            #expect(store.today.words == 0)
            #expect(store.today.wordsPerMinute == 60)
            #expect(store.today.timeSaved == 0)
            store.record(text: "😊", duration: 1, language: .ru, application: nil)
            #expect(store.today.dictations == 2)
            #expect(ActivityStore(directory: directory).entries.map(\.text) == ["😊", "👍"])
        }
    }

    @Test func historyRequiresConsentAtBothStartAndFinish() throws {
        try isolated { directory in
            let store = ActivityStore(directory: directory)
            let initialConsent = store.historyEnabled
            store.setHistoryEnabled(true)
            store.record(text: "Private", duration: 2, language: .en, application: "Example",
                         spoken: "confidential content", allowHistory: initialConsent)
            #expect(store.entries.isEmpty)
            let json = try savedData(in: directory)
            #expect(!json.contains("Example"))
            #expect(!json.contains("Private"))
            #expect(!json.contains("confidential"))
            store.setHistoryEnabled(false)
            store.record(text: "Second", duration: 1, language: .en, application: "Example", allowHistory: true)
            let loaded = ActivityStore(directory: directory)
            #expect(loaded.entries.isEmpty)
            #expect(loaded.today.dictations == 2)
            #expect(loaded.today.wordsPerMinute == 60)
        }
    }

    @Test func earlierTotalsUseTheOnlyAvailableWordCount() throws {
        let json = #"{"dictations":2,"words":10,"duration":5}"#
        let totals = try JSONDecoder().decode(ActivityStore.Totals.self, from: Data(json.utf8))
        #expect(totals.spokenWords == 10)
        #expect(totals.wordsPerMinute == 120)
    }

    @Test func optInIsNotRetroactiveAndTurningOffErasesSavedContent() throws {
        try isolated { directory in
            let store = ActivityStore(directory: directory)
            store.record(text: "Before", duration: 1, language: .en, application: nil)
            store.setHistoryEnabled(true)
            store.record(text: "Private", duration: 1, language: .en, application: "Example")
            #expect(store.entries.map(\.text) == ["Private"])
            let loaded = ActivityStore(directory: directory)
            #expect(loaded.historyEnabled)
            #expect(loaded.entries.first?.application == "Example")
            loaded.setHistoryEnabled(false)
            #expect(loaded.entries.isEmpty)
            let json = try savedData(in: directory)
            #expect(!json.contains("Private"))
            #expect(!json.contains("Example"))
            let reopened = ActivityStore(directory: directory)
            #expect(!reopened.historyEnabled)
            #expect(reopened.allTime.dictations == 2)
        }
    }

    @Test func searchAndDeletionKeepDailyStatistics() throws {
        try isolated { directory in
            let store = ActivityStore(directory: directory)
            store.setHistoryEnabled(true)
            store.record(text: "Тест", duration: 4, language: .ru, application: "Notes")
            store.record(text: "Again", duration: 1, language: .en, application: nil)
            #expect(store.matching(" ").map(\.text) == ["Again", "Тест"])
            #expect(store.matching(" тест ").first?.application == "Notes")
            #expect(store.matching("NOTES").count == 1)
            let first = try #require(store.entries.first)
            store.delete(first.id)
            #expect(ActivityStore(directory: directory).entries.map(\.text) == ["Тест"])
            store.clearHistory()
            let reopened = ActivityStore(directory: directory)
            #expect(reopened.historyEnabled)
            #expect(reopened.entries.isEmpty)
            #expect(reopened.allTime.dictations == 2)
            #expect(reopened.allTime.wordsPerMinute == 24)
        }
    }

    @Test func retentionUsesLocalDaysAcrossDaylightSaving() throws {
        try isolated { directory in
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
            var now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 0)))
            let store = ActivityStore(directory: directory, now: { now }, calendar: calendar)
            store.setHistoryEnabled(true)
            store.record(text: "First", duration: 1, language: .en, application: nil)
            now = try #require(calendar.date(byAdding: .day, value: 6, to: now))
            store.record(text: "Second", duration: 1, language: .en, application: nil)
            #expect(store.entries.count == 2)
            #expect(store.week.map(\.totals.words) == [1, 0, 0, 0, 0, 0, 1])
            now = try #require(calendar.date(byAdding: .day, value: 1, to: now))
            store.refresh()
            #expect(store.today.words == 0)
            #expect(store.allTime.words == 2)
            #expect(store.entries.map(\.text) == ["Second"])
            let json = try savedData(in: directory)
            #expect(!json.contains("First"))
            #expect(store.wouldExpireEntries(.today))
            store.setRetention(.today)
            #expect(store.entries.isEmpty)
        }
    }

    @Test func purgesExpiredHistoryAtLaunch() throws {
        try isolated { directory in
            let old = ActivityStore(directory: directory, now: { .distantPast })
            old.setHistoryEnabled(true)
            old.record(text: "Expired", duration: 2, language: .en, application: nil)
            let loaded = ActivityStore(directory: directory)
            #expect(loaded.entries.isEmpty)
            #expect(loaded.allTime.dictations == 1)
            let json = try savedData(in: directory)
            #expect(!json.contains("Expired"))
        }
    }

    @Test func readFailureNeverSilentlyOverwritesActivity() throws {
        try isolated { directory in
            let file = directory.appendingPathComponent("activity.json")
            try Data("invalid".utf8).write(to: file)
            let store = ActivityStore(directory: directory)
            #expect(store.failure == .read)
            store.record(text: "Ignored", duration: 1, language: .en, application: nil)
            store.setHistoryEnabled(true)
            #expect(try savedData(in: directory) == "invalid")
            store.resetUnreadableFile()
            #expect(store.failure == nil)
            #expect(!store.historyEnabled)
            #expect(ActivityStore(directory: directory).failure == nil)
        }
    }

    @Test func retryPersistsPendingChanges() throws {
        try isolated { directory in
            let store = ActivityStore(directory: directory)
            let occupied = directory.appendingPathComponent("activity.json")
            try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: false)
            store.record(text: "Hello", duration: 2, language: .en, application: nil)
            #expect(store.failure == .write)
            try FileManager.default.removeItem(at: occupied)
            store.retry()
            #expect(store.failure == nil)
            #expect(ActivityStore(directory: directory).today.words == 1)
        }
    }
}
