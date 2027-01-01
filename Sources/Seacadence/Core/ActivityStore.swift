import Combine
import Foundation

@MainActor
final class ActivityStore: ObservableObject {
    struct Totals: Codable, Equatable {
        let dictations: Int
        let words: Int
        let duration: TimeInterval
        let spokenWords: Int

        init(dictations: Int = 0, words: Int = 0, duration: TimeInterval = 0, spokenWords: Int? = nil) {
            self.dictations = dictations
            self.words = words
            self.duration = duration
            self.spokenWords = spokenWords ?? words
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            // Older activity files only counted the words in the final text.
            try self.init(
                dictations: values.decode(Int.self, forKey: .dictations),
                words: values.decode(Int.self, forKey: .words),
                duration: values.decode(TimeInterval.self, forKey: .duration),
                spokenWords: values.decodeIfPresent(Int.self, forKey: .spokenWords)
            )
        }

        var wordsPerMinute: Double? {
            duration > 0 && spokenWords > 0 ? Double(spokenWords) * 60 / duration : nil
        }

        // Compare the entire period with a typing speed of 40 words per minute.
        var timeSaved: TimeInterval {
            max(0, Double(words) * 60 / 40 - duration)
        }

        static func + (lhs: Self, rhs: Self) -> Self {
            Self(
                dictations: lhs.dictations + rhs.dictations,
                words: lhs.words + rhs.words,
                duration: lhs.duration + rhs.duration,
                spokenWords: lhs.spokenWords + rhs.spokenWords
            )
        }
    }

    struct Day: Identifiable {
        let date: Date
        let totals: Totals
        var id: Date { date }
    }

    struct Entry: Identifiable, Codable, Sendable {
        let id: UUID
        let date: Date
        let text: String
        let language: Language
        let application: String?
    }

    enum Retention: Int, CaseIterable, Codable {
        case today = 1, week = 7, month = 30, forever = 0

        var label: String {
            switch self {
            case .today: "Today"
            case .week: "7 days"
            case .month: "30 days"
            case .forever: "Forever"
            }
        }
    }

    enum Failure { case read, write }

    // One atomic file makes turning history off and removing its contents a single operation.
    // Nil means disabled. An empty array means enabled, with no saved dictations.
    private struct Snapshot: Codable {
        var days: [Int: Totals] = [:]
        var retention: Retention = .week
        var history: [Entry]?
    }

    @Published private var snapshot = Snapshot()
    @Published private(set) var historyEnabled = false
    @Published private(set) var failure: Failure?
    private let file: URL
    private let now: () -> Date
    private let calendar: Calendar
    private var dateChanges: AnyCancellable?

    init(
        directory: URL = URL.applicationSupportDirectory.appending(path: "Seacadence/Activity", directoryHint: .isDirectory),
        now: @escaping () -> Date = Date.init,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.file = directory.appendingPathComponent("activity.json")
        self.now = now
        self.calendar = calendar
        load()
        let center = NotificationCenter.default
        dateChanges = center.publisher(for: .NSCalendarDayChanged)
            .merge(with: center.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
    }

    var retention: Retention { snapshot.retention }
    var entries: [Entry] { snapshot.history ?? [] }
    var today: Totals { totals(on: now()) }
    var allTime: Totals { snapshot.days.values.reduce(Totals(), +) }

    var week: [Day] {
        let start = calendar.startOfDay(for: now())
        return (-6...0).compactMap { offset in
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { return nil }
            return Day(date: date, totals: totals(on: date))
        }
    }

    private static func countWords(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count { word in
            word.contains { $0.isLetter || $0.isNumber }
        }
    }

    func record(
        text: String, duration: TimeInterval, language: Language, application: String?,
        spoken: String? = nil, allowHistory: Bool = true
    ) {
        guard failure != .read, duration.isFinite, duration >= 0,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let words = Self.countWords(text)
        // A voice shortcut can expand to an entire letter or just one emoji.
        // Keep only a count of the original speech, even with history enabled.
        let spokenWords = spoken.map(Self.countWords) ?? words
        guard words > 0 || spokenWords > 0 || text.contains(where: \.isSymbol) else { return }
        let timestamp = now()
        let id = dayID(timestamp)
        let result = Totals(dictations: 1, words: words, duration: duration, spokenWords: spokenWords)
        snapshot.days[id] = (snapshot.days[id] ?? Totals()) + result
        if allowHistory && historyEnabled {
            expire()
            let entry = Entry(id: UUID(), date: timestamp, text: text, language: language, application: application)
            snapshot.history?.insert(entry, at: 0)
        }
        save()
    }

    func matching(_ query: String) -> [Entry] {
        Self.matching(query, in: entries)
    }

    nonisolated static func matching(_ query: String, in history: [Entry]) -> [Entry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return history }
        var matches: [Entry] = []
        for entry in history {
            if Task.isCancelled { return [] }
            if entry.text.localizedCaseInsensitiveContains(term) || entry.application?.localizedCaseInsensitiveContains(term) == true {
                matches.append(entry)
            }
        }
        return matches
    }

    func historyExport() -> HistoryExport? {
        refresh()
        guard historyEnabled, failure != .read, !entries.isEmpty else { return nil }
        return HistoryExport(entries: entries)
    }

    func canSave(_ export: HistoryExport, to destination: URL) -> Bool {
        guard destination.isFileURL,
              destination.resolvingSymlinksInPath().path.caseInsensitiveCompare(
                file.resolvingSymlinksInPath().path
              ) != .orderedSame else { return false }
        refresh()
        return stillContains(export)
    }

    func stillContains(_ export: HistoryExport) -> Bool {
        guard historyEnabled, failure != .read, entries.count >= export.entries.count else { return false }
        // All saved entries were in the preview. New entries only prepend, so
        // an intact snapshot is still the exact suffix, even after a long save panel.
        return entries.suffix(export.entries.count).elementsEqual(export.entries) { $0.id == $1.id }
    }

    func setHistoryEnabled(_ enabled: Bool) {
        guard failure != .read, enabled != historyEnabled else { return }
        snapshot.history = enabled ? [] : nil
        historyEnabled = enabled
        save()
    }

    func clearHistory() {
        guard historyEnabled else { return }
        snapshot.history = []
        save()
    }

    func delete(_ id: Entry.ID) {
        guard historyEnabled else { return }
        snapshot.history?.removeAll { $0.id == id }
        save()
    }

    func wouldExpireEntries(_ period: Retention) -> Bool {
        guard let cutoff = cutoff(for: period) else { return false }
        return entries.contains { $0.date < cutoff }
    }

    func setRetention(_ period: Retention) {
        guard failure != .read, period != retention else { return }
        snapshot.retention = period
        expire()
        save()
    }

    func refresh() {
        objectWillChange.send()
        if expire() { save() }
    }

    func retry() {
        switch failure {
        case .read: load()
        case .write: save()
        case nil: break
        }
    }

    /// Requires explicit confirmation to replace an unreadable file.
    func resetUnreadableFile() {
        guard failure == .read else { return }
        snapshot = Snapshot()
        historyEnabled = false
        save()
    }

    private func totals(on date: Date) -> Totals {
        snapshot.days[dayID(date)] ?? Totals()
    }

    // Store local date components so a time zone change does not move a day's counts.
    private func dayID(_ date: Date) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    private func cutoff(for period: Retention) -> Date? {
        guard period != .forever else { return nil }
        return calendar.date(byAdding: .day, value: 1 - period.rawValue, to: calendar.startOfDay(for: now()))
    }

    @discardableResult
    private func expire() -> Bool {
        guard let cutoff = cutoff(for: retention), entries.contains(where: { $0.date < cutoff }) else { return false }
        snapshot.history?.removeAll { $0.date < cutoff }
        return true
    }

    private func load() {
        do {
            snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: file))
            historyEnabled = snapshot.history != nil
            failure = nil
            if expire() { save() }
        } catch CocoaError.fileReadNoSuchFile {
            failure = nil
        } catch {
            // Don't overwrite a damaged or temporarily inaccessible file with fresh counters.
            failure = .read
        }
    }

    private func save() {
        do {
            var directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            try PrivateFile.write(JSONEncoder().encode(snapshot), to: file)
            failure = nil
        } catch {
            failure = .write
        }
    }
}
