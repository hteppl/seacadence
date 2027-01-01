import SwiftUI

/// The same physical key is shown in Settings and the menu bar popover.
struct Keycap: View {
    let key: Shortcut?
    var compact = false
    var highlighted = false
    var pressed = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 5 : 7, style: .continuous)
        let light = scheme == .light
        let lift: CGFloat = pressed ? 0 : (compact ? 1 : 2)
        HStack(spacing: compact ? 3 : 5) {
            if key == .fn {
                Image(systemName: "globe").font(.system(size: compact ? 11 : 14, weight: .medium))
            }
            Text(label)
                .font(.system(size: compact ? 12 : 16, weight: .medium, design: .rounded))
                .lineLimit(1)
        }
        .foregroundColor(highlighted ? Theme.link : Theme.ink)
        .padding(.horizontal, compact ? 5 : 10)
        .frame(minWidth: compact ? 23 : 34, minHeight: compact ? 19 : 29)
        .background {
            shape.fill(highlighted ? Theme.blue.opacity(0.65) : Theme.ink.opacity(light ? 0.26 : 0.35))
                .offset(y: lift)
            shape.fill(LinearGradient(colors: light ? [.white, Color(white: 0.945)]
                                          : [Color(white: 0.32), Color(white: 0.245)],
                                      startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(highlighted ? Theme.blue : Theme.ink.opacity(0.20), lineWidth: 1)
        }
        .offset(y: -lift / 2)
        .padding(.vertical, compact ? 1 : 2)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(key?.title ?? "Waiting for a key")
    }

    private var label: String {
        guard let key else { return "···" }
        if key.isModifier, key != .fn, let symbol = key.keycap.first {
            return "\(symbol) \(key.title)"
        }
        return key.keycap
    }
}

private struct KeycapStyle: ButtonStyle {
    let key: Shortcut
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        Keycap(key: key, highlighted: hovered, pressed: configuration.isPressed)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

struct DictationKey: View {
    @ObservedObject var model: AppModel
    private var key: Shortcut { model.preferences.shortcut }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "waveform").font(.system(size: 31, weight: .medium))
                .foregroundColor(Theme.blue)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if let capture = model.keyCapture {
                        Keycap(key: capture.candidate, highlighted: true, pressed: capture.candidate != nil)
                        Text(capture.candidate == nil ? "Press a key" : "Release to save")
                    } else {
                        Text(key.isCapsLock ? "Press" : "Hold")
                        Button(key.title) { model.beginKeyCapture() }
                            .buttonStyle(KeycapStyle(key: key))
                            .help(key == .fn
                                ? "Click to change the key. If Globe switches keyboards, set its action to “Do Nothing” in Keyboard settings."
                                : "Change dictation key (\(key.title))")
                            .accessibilityLabel("Change dictation key")
                            .accessibilityValue(key.title)
                        Text("to dictate")
                    }
                }
                .font(.system(size: 20, weight: .semibold))
                Text(detail).foregroundColor(Theme.soft).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if model.keyCapture != nil {
                Button("Cancel") { model.endKeyCapture() }.buttonStyle(.plainGray)
            } else if model.models == .failed {
                Button("Retry") { model.prepare() }.buttonStyle(.plainGray)
            } else if model.hasPermissions && !model.ready && model.models == .ready {
                Button("Retry") { model.refresh() }.buttonStyle(.plainGray)
            } else if key != .fn {
                Button("Reset to Fn") { model.endKeyCapture(choosing: .fn) }.buttonStyle(.textLink)
            }
        }
        .onDisappear { model.endKeyCapture() }
    }

    private var detail: String {
        if let capture = model.keyCapture {
            if capture.conflict { return "Choose just one key. Press Esc to cancel." }
            return "Try Fn, Control or a letter. Press Esc to cancel."
        }
        if model.models == .failed || (model.hasPermissions && !model.ready) { return model.status }
        if key.isCapsLock { return "Press again to finish. Caps Lock also changes capitalization." }
        if !key.isModifier { return "Hold for 0.3 seconds to start. A quick tap keeps its usual action." }
        if !model.hasPermissions { return "Allow both permissions below. Click the key to change it." }
        return "Click the key to change it. Release to finish. Esc cancels."
    }
}
