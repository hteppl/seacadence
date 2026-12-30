import SwiftUI
import UniformTypeIdentifiers

struct DictionaryView: View {
    private enum Tab: String, CaseIterable { case terms = "Terms", snippets = "Voice shortcuts" }
    @Binding var preferences: Preferences
    var smartReady = false
    @State var bundleID: String? = nil
    @State private var tab = Tab.terms
    @State private var confirmingRemoval = false
    @State private var invalidApp = false

    private var profile: ApplicationProfile? { preferences.profiles.first { $0.id == bundleID } }

    private func setting<T>(_ path: WritableKeyPath<ApplicationProfile, T>, fallback: Binding<T>) -> Binding<T> {
        guard let id = bundleID else { return fallback }
        return Binding(get: {
            preferences.profiles.first { $0.id == id }?[keyPath: path] ?? fallback.wrappedValue
        }, set: { value in
            if let index = preferences.profiles.firstIndex(where: { $0.id == id }) {
                preferences.profiles[index][keyPath: path] = value
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Dictionary").font(.title2.weight(.semibold))
                Spacer()
                Picker("Application", selection: $bundleID) {
                    Text("All apps").tag(String?.none)
                    ForEach(preferences.profiles) { Text($0.name).tag(Optional($0.id)) }
                }.labelsHidden().frame(maxWidth: 200)
                Button("Add app…") { chooseApp() }.buttonStyle(.plainGray)
            }
            if invalidApp { Text("Choose an application with a bundle identifier.").foregroundColor(Theme.care) }
            if let profile {
                HStack(alignment: .bottom, spacing: 12) {
                    profilePicker("Formatting", \.mode, FormattingMode.allCases) { $0.rawValue.capitalized }
                    profilePicker("Style", \.style, WritingStyle.allCases) { $0.rawValue }
                    profilePicker("Insertion", \.insertionMethod, InsertionMethod.allCases) { $0.rawValue }
                        .help((profile.insertionMethod ?? preferences.insertionMethod).insertionHelp)
                    Button("Remove app") { confirmingRemoval = true }
                        .buttonStyle(.textLink).fixedSize().padding(.bottom, 3)
                }
                .alert("Remove settings for \(profile.name)?", isPresented: $confirmingRemoval) {
                    Button("Cancel", role: .cancel) {}
                    Button("Remove", role: .destructive) {
                        bundleID = nil
                        preferences.profiles.removeAll { $0.id == profile.id }
                    }
                } message: { Text("This also removes its dictionary entries and voice shortcuts.") }
            }
            if let profile, (profile.mode ?? preferences.mode) == .smart {
                if smartReady {
                    Picker("Smart layout", selection: setting(\.smartLayout, fallback: .constant(nil))) {
                        Text("Use default").tag(SmartLayout?.none)
                        ForEach(SmartLayout.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }.frame(maxWidth: 250)
                } else {
                    Text("Clean is active until you download the Smart model in Settings.").foregroundColor(Theme.soft)
                }
            }
            Segments(items: Tab.allCases, current: tab, choose: { tab = $0 }) { Text($0.rawValue) }
            Group {
                switch tab {
                case .terms: TermsView(entries: setting(\.entries, fallback: $preferences.entries))
                case .snippets: VoiceShortcutsView(items: setting(\.snippets, fallback: $preferences.snippets))
                }
            }
            .id(bundleID)
        }
        .padding(.horizontal, 24).padding(.top, 8).padding(.bottom, 14)
    }

    private func profilePicker<Value: Hashable>(
        _ title: String, _ path: WritableKeyPath<ApplicationProfile, Value?>,
        _ options: [Value], label: @escaping (Value) -> String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 12)).foregroundColor(Theme.soft).accessibilityHidden(true)
            Picker(title, selection: setting(path, fallback: .constant(nil))) {
                Text("Use default").tag(Value?.none)
                ForEach(options, id: \.self) { Text(label($0)).tag(Optional($0)) }
            }
            .labelsHidden()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chooseApp() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.applicationBundle]
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.prompt = "Choose"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        guard let identifier = Bundle(url: url)?.bundleIdentifier else { invalidApp = true; return }
        invalidApp = false
        if !preferences.profiles.contains(where: { $0.id == identifier }) {
            preferences.profiles.append(ApplicationProfile(id: identifier, name: url.deletingPathExtension().lastPathComponent))
        }
        bundleID = identifier
    }
}

private struct VoiceShortcutsView: View {
    @Binding var items: [VoiceShortcut]
    @State private var draft = VoiceShortcut(phrase: "", replacement: "")
    private var key: String { VoiceShortcut.key(draft.phrase) }
    private var duplicate: Bool { items.contains { $0.id != draft.id && VoiceShortcut.key($0.phrase) == key } }
    private var editing: Bool { items.contains { $0.id == draft.id } }
    private var valid: Bool {
        !key.isEmpty && !duplicate && !draft.replacement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Say a shortcut on its own to insert the saved text exactly. Works in Clean and Smart.")
                .foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
            TextField("Spoken phrase, e.g. my signature", text: $draft.phrase).textFieldStyle(.roundedBorder)
            TextEditor(text: $draft.replacement)
                .font(.system(size: 13)).padding(5).frame(height: 76)
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Theme.line))
                .accessibilityLabel("Text to insert")
            HStack {
                if duplicate { Text("This phrase is already in use.").foregroundColor(Theme.care) }
                Spacer()
                if editing { Button("Cancel") { reset() }.buttonStyle(.plainGray) }
                Button(editing ? "Save" : "Add shortcut") {
                    if let index = items.firstIndex(where: { $0.id == draft.id }) { items[index] = draft }
                    else { items.append(draft) }
                    reset()
                }.buttonStyle(.primary).disabled(!valid)
            }
            Separator()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            Text(item.phrase).fontWeight(.medium).frame(maxWidth: .infinity, alignment: .leading)
                            Text(item.replacement).lineLimit(2).foregroundColor(Theme.soft)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Button("Edit") { draft = item }.buttonStyle(.textLink)
                            Button {
                                items.removeAll { $0.id == item.id }
                                if draft.id == item.id { reset() }
                            } label: { Image(systemName: "trash") }.buttonStyle(.plain)
                                .accessibilityLabel("Delete \(item.phrase)")
                        }.padding(.vertical, 10)
                        Separator()
                    }
                }
            }
        }
    }

    private func reset() { draft = VoiceShortcut(phrase: "", replacement: "") }
}
