import SwiftUI

private func elapsed(_ seconds: TimeInterval) -> String {
    if seconds > 0 && seconds < 1 { return "<1s" }
    let value = Int(seconds.rounded())
    if value >= 3_600 { return "\(value / 3_600)h \(value / 60 % 60)m" }
    if value >= 60 { return "\(value / 60)m \(value % 60)s" }
    return "\(value)s"
}

struct TodayView: View {
    @ObservedObject var store: ActivityStore

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Separator()
                Text("Today").font(.system(size: 11)).foregroundColor(Theme.soft)
                    .fixedSize().accessibilityAddTraits(.isHeader)
                Separator()
            }
            if store.failure == .read {
                Text("Activity unavailable").foregroundColor(Theme.care)
            } else {
                let totals = store.today
                row("Words", icon: "text.word.spacing", value: totals.words.formatted())
                row("Time saved", icon: "clock", value: elapsed(totals.timeSaved))
                    .help("Estimated against typing at 40 words per minute.")
            }
        }
        .font(.system(size: 13))
        .foregroundColor(Theme.ink)
    }

    private func row(_ title: String, icon: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundColor(Theme.blue).frame(width: 17).accessibilityHidden(true)
            Text(title)
            Spacer()
            Text(value).monospacedDigit().fontWeight(.semibold)
        }
        .accessibilityElement(children: .combine)
    }
}

struct OverviewView: View {
    @ObservedObject var store: ActivityStore
    private enum Period: String, CaseIterable { case today = "Today", week = "7 days", all = "All time" }
    @State private var period = Period.today

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Overview").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                ActivityError(store: store)
                if store.failure != .read {
                    Segments(items: Period.allCases, current: period, choose: { period = $0 }) { Text($0.rawValue) }
                    let summary = totals
                    HStack(spacing: 12) {
                        metric("Words", summary.words.formatted())
                        metric("Dictations", summary.dictations.formatted())
                        metric("Speaking time", elapsed(summary.duration))
                    }
                    HStack(spacing: 12) {
                        let rate = summary.wordsPerMinute?.formatted(.number.precision(.fractionLength(0)))
                        metric("Words per minute", rate ?? "—")
                        metric("Time saved", elapsed(summary.timeSaved))
                    }
                    Text("Speaking speed uses the words you said. Time saved assumes typing the final text at 40 words per minute.")
                        .font(.system(size: 12)).foregroundColor(Theme.soft)
                    Separator()
                    WeekChart(days: store.week)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 13))
        .foregroundColor(Theme.ink)
        .onAppear { store.refresh() }
    }

    private var totals: ActivityStore.Totals {
        switch period {
        case .today: store.today
        case .week: store.week.map(\.totals).reduce(ActivityStore.Totals(), +)
        case .all: store.allTime
        }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 12)).foregroundColor(Theme.soft)
            Text(value).font(.system(size: 21, weight: .semibold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct WeekChart: View {
    let days: [ActivityStore.Day]

    var body: some View {
        let peak = max(1, days.map(\.totals.words).max() ?? 0)
        VStack(alignment: .leading, spacing: 12) {
            Text("Words in the last 7 days").fontWeight(.semibold)
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(days) { day in
                    let count = day.totals.words
                    let height = CGFloat(count) / CGFloat(peak) * 70
                    VStack(spacing: 5) {
                        Text(count.formatted()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                        RoundedRectangle(cornerRadius: 3)
                            .fill(count == 0 ? Theme.track : Theme.blue)
                            .frame(width: 22, height: max(2, height))
                        Text(day.date, format: .dateTime.weekday(.abbreviated)).foregroundColor(Theme.soft)
                    }
                    .font(.system(size: 11))
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(day.date, style: .date))
                    .accessibilityValue(Text("\(count) words"))
                }
            }
        }
    }
}

struct HistoryView: View {
    @ObservedObject var store: ActivityStore
    let copy: (String) -> Void
    @State private var query = ""
    @State private var copied: UUID?
    @State private var confirmation: Confirmation?
    @State private var export: HistoryExport?
    @State private var filtered: (request: Search, entries: [ActivityStore.Entry])?

    // Entries are immutable. A prepend changes the first ID and a deletion
    // changes the count, so unrelated redraws don't need another full scan.
    private struct Search: Equatable, Sendable {
        let term: String
        let newest: UUID?
        let count: Int
    }

    private var search: Search {
        Search(term: query.trimmingCharacters(in: .whitespacesAndNewlines),
               newest: store.entries.first?.id, count: store.entries.count)
    }

    private enum Confirmation: Identifiable {
        case disable, clear, delete(UUID), shorten(ActivityStore.Retention)
        var id: String { title }
        var title: String {
            switch self {
            case .disable: "Turn off history and delete all saved text?"
            case .clear: "Delete all saved dictations?"
            case .delete: "Delete this dictation?"
            case .shorten: "Delete dictations outside this period?"
            }
        }
    }

    var body: some View {
        Group {
            if let export, store.historyEnabled {
                HistoryExportView(store: store, export: export) { self.export = nil }
            } else {
                history
            }
        }
        .onChange(of: search) { _ in
            if let export, !store.stillContains(export) { self.export = nil }
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("History").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Toggle("Save history", isOn: enabled).toggleStyle(.switch).controlSize(.small)
                    .disabled(store.failure == .read)
            }
            ActivityError(store: store)
            if store.historyEnabled {
                HStack {
                    Picker("Keep for", selection: retention) {
                        ForEach(ActivityStore.Retention.allCases, id: \.self) { period in
                            Text(period.label).tag(period)
                        }
                    }
                    .fixedSize()
                    Spacer()
                    Button { export = store.historyExport() } label: {
                        Label("Export all", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.plainGray)
                    .disabled(store.entries.isEmpty || store.failure == .read)
                    .padding(.trailing, 6)
                    Button("Clear history") { confirmation = .clear }
                        .buttonStyle(.textLink).disabled(store.entries.isEmpty)
                }
                TextField("Search text or app", text: $query).textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search text or app")
                results
            } else if store.failure != .read {
                Text("History is off. Turn it on to save text, language and app names on this Mac. Audio is never saved.")
                    .foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
                Text("Daily word counts and speaking time are available in Overview even when history is off.")
                    .foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
                Spacer()
            } else {
                Spacer()
            }
        }
        .padding(20)
        .font(.system(size: 13))
        .foregroundColor(Theme.ink)
        .onAppear { store.refresh() }
        .onDisappear { filtered = nil }
        .task(id: search) {
            filtered = nil
            let request = search
            guard !request.term.isEmpty, request.count > 0 else { return }
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let lookup = Task.detached(priority: .userInitiated) { [entries = store.entries] in
                ActivityStore.matching(request.term, in: entries)
            }
            let matches = await withTaskCancellationHandler {
                await lookup.value
            } onCancel: { lookup.cancel() }
            if !Task.isCancelled, request == search { filtered = (request, matches) }
        }
        .alert(item: $confirmation) { action in
            Alert(
                title: Text(action.title),
                message: Text("This cannot be undone. Your daily statistics will stay in Overview."),
                primaryButton: .destructive(Text("Delete")) { confirm(action) },
                secondaryButton: .cancel()
            )
        }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copied = nil
        }
    }

    @ViewBuilder private var results: some View {
        let request = search
        let current = request.term.isEmpty || request.count == 0
            ? store.entries : (filtered?.request == request ? filtered?.entries : nil)
        if let current, !current.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(current) { entry in
                        Separator()
                        entryRow(entry)
                    }
                }
            }
        } else {
            let empty = store.entries.isEmpty ? "Your next dictation will appear here." : "No matching dictations."
            Text(current == nil ? "Searching…" : empty).foregroundColor(Theme.soft)
            Spacer()
        }
    }

    private var enabled: Binding<Bool> {
        Binding(get: { store.historyEnabled }, set: { value in
            if !value && !store.entries.isEmpty {
                confirmation = .disable
            } else {
                store.setHistoryEnabled(value)
                query = ""
            }
        })
    }

    private var retention: Binding<ActivityStore.Retention> {
        Binding(get: { store.retention }, set: { period in
            if store.wouldExpireEntries(period) {
                confirmation = .shorten(period)
            } else {
                store.setRetention(period)
            }
        })
    }

    private func confirm(_ action: Confirmation) {
        switch action {
        case .disable: store.setHistoryEnabled(false); query = ""
        case .clear: store.clearHistory(); query = ""
        case .delete(let id): store.delete(id)
        case .shorten(let period): store.setRetention(period)
        }
    }

    private func entryRow(_ entry: ActivityStore.Entry) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(entry.date, format: .dateTime.day().month().hour().minute())
                Text(entry.language.name)
                if let app = entry.application { Text(app).lineLimit(1) }
                Spacer(minLength: 0)
                Button(copied == entry.id ? "Copied" : "Copy") {
                    copy(entry.text)
                    copied = entry.id
                }
                .buttonStyle(.textLink)
                Button { confirmation = .delete(entry.id) } label: { Image(systemName: "trash") }
                    .buttonStyle(.plain).help("Delete dictation").accessibilityLabel("Delete dictation")
            }
            .font(.system(size: 12)).foregroundColor(Theme.soft)
            Text(verbatim: entry.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ActivityError: View {
    @ObservedObject var store: ActivityStore
    @State private var resetting = false

    var body: some View {
        if let failure = store.failure {
            VStack(alignment: .leading, spacing: 6) {
                Text(failure == .read
                    ? "Couldn’t open local activity. New dictations won’t be saved."
                    : "Couldn’t save changes. Data on disk may still include earlier history and settings.")
                    .foregroundColor(Theme.care).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Retry") { store.retry() }.buttonStyle(.textLink)
                    if failure == .read {
                        Button("Reset activity…") { resetting = true }.buttonStyle(.textLink)
                    }
                }
            }
            .alert("Reset local activity?", isPresented: $resetting) {
                Button("Reset", role: .destructive) { store.resetUnreadableFile() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes all saved dictations and statistics. It cannot be undone.")
            }
        }
    }
}
