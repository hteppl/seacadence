import SwiftUI

struct TermsView: View {
    @Binding var entries: [DictionaryEntry]
    @State private var draft = DictionaryEntry(spoken: "", written: "")
    @FocusState private var focused: Bool

    private var written: String { draft.written.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var spoken: String { draft.spoken.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var editing: Bool { entries.contains { $0.id == draft.id } }
    private var duplicate: Bool {
        entries.contains { entry in
            guard entry.id != draft.id else { return false }
            if spoken.isEmpty { return entry.spoken.isEmpty && entry.written.lowercased() == written.lowercased() }
            return entry.spoken.lowercased() == spoken.lowercased()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("The first 32 distinct terms guide recognition. Spoken phrases trigger replacements in Clean and Smart.")
                .foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .bottom, spacing: 10) {
                field("Written term", "Searoom", $draft.written).focused($focused)
                field("Spoken phrase (optional)", "Сирум", $draft.spoken)
                if editing {
                    Button("Cancel") { reset() }.buttonStyle(.plainGray)
                }
                Button(editing ? "Save" : "Add", action: save)
                    .buttonStyle(.primary).disabled(!valid)
            }
            .onSubmit(save)
            if duplicate { Text("This entry is already in your dictionary.").foregroundColor(Theme.care) }
            Separator()
            if entries.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "book").font(.system(size: 26)).foregroundColor(Theme.blue)
                    Text("No terms yet").fontWeight(.medium)
                    Text("Add names, projects and technical terms.").foregroundColor(Theme.soft)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { entry in
                            HStack(spacing: 12) {
                                Text(entry.written).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                                Text(entry.spoken.isEmpty ? "Hint only" : entry.spoken).foregroundColor(Theme.soft)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button("Edit") { draft = entry; focused = true }.buttonStyle(.textLink)
                                Button {
                                    entries.removeAll { $0.id == entry.id }
                                    if entry.id == draft.id { reset() }
                                } label: { Image(systemName: "trash") }
                                    .buttonStyle(.plain).foregroundColor(Theme.soft)
                                    .accessibilityLabel("Remove \(entry.written)")
                            }
                            .padding(.vertical, 10)
                            Separator()
                        }
                    }
                }
            }
        }
        .padding(.top, 6)
    }

    private func field(_ label: String, _ example: String, _ value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).foregroundColor(Theme.soft).font(.system(size: 12))
            TextField(label, text: value, prompt: Text(example)).labelsHidden().textFieldStyle(.roundedBorder)
        }
    }

    private var valid: Bool { !written.isEmpty && !duplicate }
    private func save() {
        guard valid else { return }
        let entry = DictionaryEntry(id: draft.id, spoken: spoken, written: written)
        if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index] = entry }
        else { entries.append(entry) }
        reset()
        focused = true
    }

    private func reset() { draft = DictionaryEntry(spoken: "", written: "") }
}
