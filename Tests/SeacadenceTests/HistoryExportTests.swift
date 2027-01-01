import Foundation
import Testing
@testable import Seacadence

@MainActor
struct HistoryExportTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var destination: URL { directory.appendingPathComponent("export.json") }
    private var activity: URL { directory.appendingPathComponent("activity.json") }

    @Test func noExportWithoutReadableSavedHistory() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ActivityStore(directory: directory)
        #expect(store.historyExport() == nil)
        store.setHistoryEnabled(true)
        store.record(text: "Excluded", duration: 1, language: .en, application: nil, allowHistory: false)
        #expect(store.historyExport() == nil)
        try Data("invalid".utf8).write(to: activity)
        let unreadable = ActivityStore(directory: directory)
        #expect(unreadable.failure == .read)
        #expect(unreadable.historyExport() == nil)
    }

    @Test func bothFormatsUseTheFullSnapshotNewestFirst() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var now = Date(timeIntervalSince1970: 1_767_225_600.125)
        let store = ActivityStore(directory: directory, now: { now })
        store.setHistoryEnabled(true)
        let multiline = "Привіт 👩‍💻\n\n\"Cafe\u{301}\" — тест.\n"
        store.record(text: multiline, duration: 2, language: .uk, application: nil)
        now.addTimeInterval(60)
        store.record(text: "Ответ", duration: 1, language: .ru, application: "Notes")
        #expect(store.matching("Ответ").count == 1)
        let export = try #require(store.historyExport())
        let ids = store.entries.map(\.id.uuidString)
        try #require(ids.count == 2)
        store.record(text: "Later", duration: 1, language: .en, application: nil)
        #expect(store.stillContains(export))
        #expect(store.canSave(export, to: destination))
        #expect(!store.canSave(export, to: activity))
        #expect(export.entries.map(\.text) == ["Ответ", multiline])

        let json = try export.content(for: .json)
        let rows = try JSONDecoder().decode([[String: String]].self, from: Data(json.utf8))
        #expect(rows == [
            ["id": ids[0], "date": "2026-01-01T00:01:00.125Z", "language": "ru", "application": "Notes", "text": "Ответ"],
            ["id": ids[1], "date": "2026-01-01T00:00:00.125Z", "language": "uk", "text": multiline]
        ])
        let plain = try export.content(for: .text)
        let bytes = Data(plain.utf8)
        for value in ids + ["Russian", "Ukrainian", "Notes", "2026-01-01", "00:01:00", "Ответ", multiline] {
            #expect(bytes.range(of: Data(value.utf8)) != nil)
        }
        #expect(!plain.contains("Later"))
        let newer = try #require(plain.range(of: ids[0]))
        let older = try #require(plain.range(of: ids[1]))
        #expect(newer.lowerBound < older.lowerBound)
        store.delete(try #require(export.entries.last?.id))
        #expect(store.entries.count == export.entries.count)
        #expect(!store.stillContains(export))
        #expect(!store.canSave(export, to: destination))
    }

    @Test(arguments: HistoryExport.Format.allCases)
    func cancelledPreviewStopsRendering(_ format: HistoryExport.Format) async {
        let export = HistoryExport(entries: [
            .init(id: UUID(), date: .now, text: "One", language: .en, application: nil)
        ])
        let cancelled = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return (try? export.content(for: format)) == nil
        }.value
        #expect(cancelled)
    }

    @Test func writingPreservesPreviewAndDoesNotLeavePartialFiles() throws {
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        try Data("previous".utf8).write(to: destination)
        let preview = "Первая строка\n'quoted'\n🍎"
        try HistoryExport.write(preview, to: destination)
        #expect(try Data(contentsOf: destination) == Data(preview.utf8))
        let attributes = try files.attributesOfItem(atPath: destination.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let blocked = directory.appendingPathComponent("folder")
        try files.createDirectory(at: blocked, withIntermediateDirectories: false)
        #expect(throws: Error.self) { try HistoryExport.write(preview, to: blocked) }
        #expect(try files.contentsOfDirectory(atPath: directory.path).sorted() == ["export.json", "folder"])
    }

    @Test func savingRechecksRetentionAndConsentWithoutWaitingForRefresh() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        var now = Date(timeIntervalSince1970: 1_767_225_600)
        let store = ActivityStore(directory: directory, now: { now }, calendar: calendar)
        store.setHistoryEnabled(true)
        store.setRetention(.week)
        store.record(text: "Old", duration: 1, language: .en, application: nil)
        now.addTimeInterval(86_400)
        store.record(text: "Recent", duration: 1, language: .en, application: nil)
        let both = try #require(store.historyExport())
        now.addTimeInterval(6 * 86_400)
        #expect(!store.canSave(both, to: destination))
        let recent = try #require(store.historyExport())
        #expect(recent.entries.map(\.text) == ["Recent"])
        store.setHistoryEnabled(false)
        #expect(!store.canSave(recent, to: destination))
        #expect(store.historyExport() == nil)
    }
}
