import SwiftUI

struct PanelView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var dictation: Dictation

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Seacadence").fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.textLink)
            }
            HStack(spacing: 10) {
                Image(systemName: "waveform").font(.system(size: 19, weight: .medium))
                    .foregroundColor(Theme.blue)
                VStack(alignment: .leading, spacing: 3) {
                    if model.ready {
                        HStack(spacing: 5) {
                            Text(model.preferences.shortcut.isCapsLock ? "Press" : "Hold")
                            Button { model.openWindow(.settings) } label: {
                                Keycap(key: model.preferences.shortcut, compact: true)
                            }.buttonStyle(.plain).help("Change dictation key in Settings")
                            Text("to dictate")
                        }.fontWeight(.medium)
                    } else {
                        Text(model.status).fontWeight(.medium)
                    }
                    Text(model.ready ? (model.preferences.shortcut.isCapsLock
                         ? "Press again to finish. Esc cancels." : "Release to insert. Esc cancels.")
                         : "Open settings to check access.")
                        .font(.system(size: 12)).foregroundColor(Theme.soft)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 14)
            TodayView(store: model.activity).padding(.bottom, 12)
            HStack {
                Separator()
                Text("Dictation").fixedSize().font(.system(size: 11)).foregroundColor(Theme.soft)
                Separator()
            }
            VStack(spacing: 8) {
                row("Language", model.preferences.language.name)
                row("Microphone", model.input)
                row("Formatting", model.preferences.mode == .smart && !model.smartReady ? "Clean" : model.preferences.mode.rawValue.capitalized)
            }
            .padding(.vertical, 10)
            if dictation.lastText != nil {
                HStack(spacing: 16) {
                    Button("Copy last dictation") { dictation.copyLast() }
                    if let original = dictation.lastOriginal {
                        Button("Copy original") { dictation.copy(original) }
                    }
                }.buttonStyle(.textLink).padding(.bottom, 8)
            }
            Button("Open Seacadence") { model.openWindow(model.ready ? .overview : .settings) }
                .buttonStyle(PlainButton(primary: true, wide: true)).padding(.vertical, 6)
            HStack {
                Label("On this Mac", systemImage: "lock").foregroundColor(Theme.soft)
                Spacer()
                Button("Settings") { model.openWindow(.settings) }.buttonStyle(.textLink)
            }
            .font(.system(size: 12)).padding(.top, 4)
        }
        .padding(EdgeInsets(top: 12, leading: 14, bottom: 14, trailing: 14))
        .frame(width: 300)
        .font(.system(size: 13))
        .foregroundColor(Theme.ink)
        .background(Theme.paper)
    }

    private func row(_ title: String, _ detail: String) -> some View {
        HStack {
            Text(title).fixedSize()
            Spacer()
            Text(detail).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(detail)
        }
    }
}
