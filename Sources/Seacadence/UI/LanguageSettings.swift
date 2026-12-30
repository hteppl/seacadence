import SwiftUI

extension Preferences {
    mutating func reconcileLanguages(with installed: Set<LanguagePack>) {
        let available = Language.available(in: installed)
        autoLanguages = available.filter { autoLanguages.contains($0) }
        if autoLanguages.isEmpty { autoLanguages = Language.builtIn }
        if !autoLanguages.contains(preferredLanguage) { preferredLanguage = autoLanguages[0] }
        if language != .auto && !available.contains(language) { language = preferredLanguage }
    }
}

struct LanguageSettings: View {
    @Binding var preferences: Preferences
    @State private var managing = false
    @State private var installed: Set<LanguagePack> = []
    @State private var ready = false

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Language").fontWeight(.medium)
                Text(preferences.language == .auto ? "Detect once per dictation." : "Choose the main language you speak.")
                    .font(.system(size: 12)).foregroundColor(Theme.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("Manage") { managing = true }
                .buttonStyle(.plainGray).disabled(!ready)
            Picker("Language", selection: $preferences.language) {
                Text(Language.auto.name).tag(Language.auto)
                ForEach(Language.available(in: installed), id: \.self) { Text($0.name).tag($0) }
                if !ready, preferences.language.pack != nil {
                    Text(preferences.language.name).tag(preferences.language)
                }
            }
            .labelsHidden().fixedSize().disabled(!ready)
        }
        .padding(.vertical, 11)
        .task {
            let packs = await LanguagePacks.shared.installed()
            guard !Task.isCancelled else { return }
            installed = packs
            var updated = preferences
            updated.reconcileLanguages(with: packs)
            if updated != preferences { preferences = updated }
            ready = true
        }
        .sheet(isPresented: $managing) {
            LanguageManager(preferences: $preferences, installed: $installed)
        }
    }
}

private struct LanguageManager: View {
    @Binding var preferences: Preferences
    @Binding var installed: Set<LanguagePack>
    @Environment(\.dismiss) private var dismiss
    @State private var pending: LanguagePack?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Languages").font(.system(size: 20, weight: .semibold))
            Text("Auto chooses one language per dictation from the selection below.")
                .foregroundColor(Theme.soft)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), spacing: 9) {
                ForEach(Language.available(in: installed), id: \.self) { language in
                    Toggle(language.name, isOn: enabled(language))
                        .toggleStyle(.checkbox)
                        .disabled(preferences.autoLanguages == [language])
                }
            }
            HStack {
                Text("For short, uncertain phrases")
                Spacer()
                Picker("Preferred language", selection: $preferences.preferredLanguage) {
                    ForEach(preferences.autoLanguages, id: \.self) { Text($0.name).tag($0) }
                }.labelsHidden().frame(width: 148, alignment: .trailing)
            }
            Separator()
            VStack(alignment: .leading, spacing: 4) {
                Text("Additional languages").fontWeight(.medium)
                Text("Download once from Hugging Face. Dictation works offline.")
                    .foregroundColor(Theme.soft).font(.system(size: 12))
            }
            ForEach(LanguagePack.allCases, id: \.self) { pack in
                HStack {
                    Text(pack.languages.map(\.name).joined(separator: ", "))
                    Spacer()
                    if pending == pack {
                        ProgressView().controlSize(.small)
                        Button("Cancel") { pending = nil }.buttonStyle(.textLink)
                    } else {
                        let size = ByteCountFormatter.string(fromByteCount: Int64(pack.downloadSize), countStyle: .file)
                        Button(installed.contains(pack) ? "Remove" : "Download \(size)") { pending = pack }
                            .buttonStyle(.plainGray)
                            .disabled(pending != nil)
                    }
                }
            }
            Separator()
            HStack {
                if let error { Text(error).foregroundColor(Theme.care) }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.primary).keyboardShortcut(.defaultAction)
                    .disabled(pending != nil)
            }
        }
        .padding(22).frame(width: 490)
        .font(.system(size: 13)).foregroundColor(Theme.ink).background(Theme.paper)
        .interactiveDismissDisabled(pending != nil)
        .task(id: pending) {
            guard let pack = pending else { return }
            error = nil
            let removing = installed.contains(pack)
            do {
                if removing { try await LanguagePacks.shared.remove(pack) }
                else { try await LanguagePacks.shared.download(pack) }
                if removing { installed.remove(pack) } else { installed.insert(pack) }
                preferences.reconcileLanguages(with: installed)
            } catch {
                guard !Task.isCancelled else { return }
                self.error = removing ? "Couldn’t remove the pack. Try again."
                    : "Couldn’t download or verify the pack. Try again."
            }
            if !Task.isCancelled { pending = nil }
        }
    }

    private func enabled(_ language: Language) -> Binding<Bool> {
        Binding {
            preferences.autoLanguages.contains(language)
        } set: { enabled in
            var next = preferences
            if enabled { next.autoLanguages.append(language) }
            else { next.autoLanguages.removeAll { $0 == language } }
            next.reconcileLanguages(with: installed)
            preferences = next
        }
    }
}
