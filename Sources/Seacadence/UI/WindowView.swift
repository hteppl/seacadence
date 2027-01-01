import SwiftUI
import AVFoundation

struct WindowView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            Segments(items: Section.allCases, current: model.section, spacing: 5, hasShortcuts: true) {
                model.section = $0
            } label: { section in
                Label(section.rawValue, systemImage: section.symbol)
            }
            .frame(width: 536)
            .padding(.vertical, 16)

            switch model.section {
            case .settings: SettingsView(model: model)
            case .overview: OverviewView(store: model.activity)
            case .history: HistoryView(store: model.activity) { model.dictation.copy($0) }
            case .dictionary: DictionaryView(preferences: $model.preferences, smartReady: model.smartReady)
            }
            Separator()
            HStack(spacing: 6) {
                Image(systemName: "lock")
                PrivacyLabel(store: model.activity)
                Spacer()
                Text("v\(version)").monospacedDigit()
            }
            .foregroundColor(Theme.soft).font(.system(size: 12))
            .padding(.horizontal, 22).padding(.vertical, 12)
        }
        .frame(minWidth: 600, minHeight: 500)
        .font(.system(size: 13))
        .foregroundColor(Theme.ink)
        .background(Theme.paper)
    }
}

private struct PrivacyLabel: View {
    @ObservedObject var store: ActivityStore

    var body: some View {
        Text(store.historyEnabled ? "On this Mac · History on" : "On this Mac · History off")
    }
}

extension InsertionMethod {
    var insertionHelp: String {
        switch self {
        case .automatic: "Choose a method based on the focused field."
        case .direct: "Insert through Accessibility only. Some editors don’t support direct insertion."
        case .paste: "Use the clipboard temporarily. Restore its contents if they haven’t changed."
        case .typing: "Send one short Unicode event (up to 20 UTF-16 units). Longer text and terminal input require Copy."
        }
    }
}

private struct SettingsView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                DictationKey(model: model).padding(.bottom, 24)
                heading("Access")
                row("Microphone", model.microphone == .authorized ? model.input : "Record when you start dictation or a voice edit.") {
                    if model.microphone == .authorized { allowed }
                    else {
                        Button(model.microphone == .notDetermined ? "Allow…" : "Open Settings…") {
                            model.requestMicrophone()
                        }.buttonStyle(.primary)
                    }
                }
                Separator()
                row("Accessibility", "Detect the shortcut and insert text into the original field.") {
                    if model.access { allowed }
                    else { Button("Open Settings…") { model.requestAccess() }.buttonStyle(.plainGray) }
                }
                heading("Dictation").padding(.top, 14)
                if model.microphone == .authorized {
                    row("Input device", "Choose a microphone for Seacadence.") {
                        Picker("Input device", selection: $model.preferences.microphoneUID) {
                            Text("System default").tag(String?.none)
                            ForEach(model.devices) { device in
                                Text(device.name).tag(Optional(device.id))
                            }
                            if let uid = model.preferences.microphoneUID, !model.devices.contains(where: { $0.id == uid }) {
                                Text("Unavailable").tag(Optional(uid))
                            }
                        }.labelsHidden().frame(width: 190, alignment: .trailing)
                    }
                    Separator()
                }
                LanguageSettings(preferences: $model.preferences)
                Separator()
                row("Recording overlay", overlayDetail) {
                    Picker("Recording overlay", selection: $model.preferences.recordingOverlay) {
                        ForEach(RecordingOverlay.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().frame(width: 168, alignment: .trailing)
                }
                Separator()
                formatting
                heading("Shortcuts").padding(.top, 14)
                row("Hands-free", handsFreeDetail) {
                    let key = model.preferences.shortcut
                    Toggle("Hands-free", isOn: key.isModifier && !key.isCapsLock
                        ? $model.preferences.handsFreeEnabled : .constant(key.isCapsLock)).labelsHidden()
                        .toggleStyle(.switch).controlSize(.small)
                        .disabled(!key.isModifier || key.isCapsLock)
                }
                Separator()
                row("Insert last dictation", "Insert the last result into the current field.") {
                    HStack {
                        Picker("Insert last dictation", selection: $model.preferences.reinsertShortcut) {
                            ForEach(ReinsertShortcut.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.labelsHidden().disabled(!model.preferences.reinsertEnabled)
                        Toggle("Reinsert", isOn: $model.preferences.reinsertEnabled).labelsHidden()
                            .toggleStyle(.switch).controlSize(.small)
                    }
                }
                Separator()
                row("Launch at login", "Start Seacadence in the menu bar.") { LoginToggle() }
            }
            .frame(maxWidth: 660)
            .padding(.horizontal, 26).padding(.top, 10).padding(.bottom, 16)
            .frame(maxWidth: .infinity)
        }
    }

    private var overlayDetail: String {
        switch model.preferences.recordingOverlay {
        case .waveform: "Drag the wave to move it. Resize from the bottom right."
        case .hidden: "Show recording status in the menu bar only."
        default: "Drag the preview to move it. Resize from the bottom right."
        }
    }

    private var timingDetail: String {
        let timing = model.preferences.insertionTiming
        if timing == .onRelease { return "Insert the full text once you finish speaking." }
        let interval = timing == .live ? "as you speak" : "every 3 words"
        switch model.preferences.insertionMethod {
        case .automatic: return "Insert \(interval) in supported fields and JetBrains terminals. Some terminals can only add words."
        case .direct: return "Update the draft \(interval) in supported native fields with no text selected."
        case .paste: return "Paste \(interval) in JetBrains terminals. Other apps wait until you finish."
        case .typing: return "Typing waits until you finish. Choose Automatic to see a draft as you speak."
        }
    }

    private var handsFreeDetail: String {
        let key = model.preferences.shortcut
        if key.isCapsLock { return "Caps Lock always toggles dictation on and off." }
        if !key.isModifier { return "Choose Fn or a modifier to use double-tap. Two quick taps still type normally." }
        return "Double-tap \(key.title) to start. Tap again to finish."
    }

    private var modeDetail: String {
        switch model.preferences.mode {
        case .raw: return "Keep the words and punctuation from TinyASR."
        case .clean: return "Apply replacements and tidy spacing and simple numbers."
        case .smart:
            guard model.smartReady else { return "Download the model below to use Smart. Clean runs until it’s ready." }
            if model.preferences.insertionTiming == .live && model.preferences.smartLayout == .automatic {
                return "Smart revises words during pauses in supported fields and checks the full text when you finish."
            }
            return "Remove fillers and keep your final corrections. Check the result for mistakes."
        }
    }

    @ViewBuilder private var formatting: some View {
        row("Formatting", modeDetail) {
            Segments(items: FormattingMode.allCases, current: model.preferences.mode) {
                model.preferences.mode = $0
            } label: { Text($0.rawValue.capitalized) }
            .frame(width: 201)
        }
        Separator()
        row("Text style", "Applied after formatting in Clean and Smart.") {
            Picker("Style", selection: $model.preferences.style) {
                ForEach(WritingStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 168, alignment: .trailing)
        }
        Separator()
        row("Insertion method", model.preferences.insertionMethod.insertionHelp) {
            Picker("Insertion method", selection: $model.preferences.insertionMethod) {
                ForEach(InsertionMethod.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 168, alignment: .trailing)
        }
        Separator()
        row("Insertion timing", timingDetail) {
            Picker("Insertion timing", selection: $model.preferences.insertionTiming) {
                ForEach(InsertionTiming.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().frame(width: 168, alignment: .trailing)
        }
        .help("In native fields, Esc removes an unchanged draft. In JetBrains terminals, each fragment uses the clipboard and already pasted text may remain after Esc.")
        heading("Smart").padding(.top, 14)
        SmartSettings(model: model.smartModel)
        if model.smartReady {
            Separator()
            row("Layout", "Choose how Smart formats your dictation.") {
                Picker("Smart layout", selection: $model.preferences.smartLayout) {
                    ForEach(SmartLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().frame(width: 168, alignment: .trailing)
            }
            Separator()
            row("Voice edits", "Select text and hold ⌃⌥E to give an instruction. Review the edit before replacing the selection.") {
                Toggle("Voice edits", isOn: $model.preferences.voiceEditsEnabled).labelsHidden()
                    .toggleStyle(.switch).controlSize(.small)
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundColor(Theme.soft)
            .accessibilityAddTraits(.isHeader)
    }

    private var allowed: some View {
        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundColor(Theme.safe)
    }

    private func row<Content: View>(_ title: String, _ detail: String, @ViewBuilder control: () -> Content) -> some View {
        HStack(spacing: 20) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.system(size: 12)).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control().fixedSize()
        }
        .padding(.vertical, 11)
    }
}
