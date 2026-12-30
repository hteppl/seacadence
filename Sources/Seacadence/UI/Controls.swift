import SwiftUI

/// Gray, or blue for the one main action of a window.
struct PlainButton: ButtonStyle {
    var primary = false
    var wide = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(primary ? .medium : .regular)
            .frame(maxWidth: wide ? .infinity : nil)
            .padding(.horizontal, primary ? 16 : 12)
            .padding(.vertical, primary ? 6 : 4)
            .foregroundColor(primary && isEnabled ? .white : Theme.ink)
            .background(primary && isEnabled ? Theme.button : Theme.track, in: RoundedRectangle(cornerRadius: 6))
            .brightness(configuration.isPressed ? -0.08 : 0)
            .opacity(isEnabled ? 1 : 0.55)
            .contentShape(Rectangle())
    }
}

/// Text only, for small actions next to something else.
struct LinkButton: ButtonStyle {
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundColor(Theme.link)
            .underline(hovered)
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

extension ButtonStyle where Self == PlainButton {
    static var plainGray: PlainButton { PlainButton() }
    static var primary: PlainButton { PlainButton(primary: true) }
}

extension ButtonStyle where Self == LinkButton {
    static var textLink: LinkButton { LinkButton() }
}

/// A row of exclusive buttons, one of them raised. None is marked when `current` is not among the items.
struct Segments<Value: Hashable, Label: View>: View {
    let items: [Value]
    let current: Value
    var spacing = 4.0
    /// Command and 1, 2, 3… choose the items in order.
    var hasShortcuts = false
    let choose: (Value) -> Void
    @ViewBuilder let label: (Value) -> Label

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.element) { index, item in
                let isCurrent = item == current
                Button {
                    choose(item)
                } label: {
                    label(item)
                        .fontWeight(isCurrent ? .semibold : .regular)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, spacing)
                        .background {
                            if isCurrent {
                                RoundedRectangle(cornerRadius: 6).fill(Theme.paper)
                                    .shadow(color: .black.opacity(0.16), radius: 1, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(hasShortcuts ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)"))) : nil)
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.track, in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A hairline between rows.
struct Separator: View {
    var body: some View { Rectangle().fill(Theme.line).frame(height: 1) }
}

