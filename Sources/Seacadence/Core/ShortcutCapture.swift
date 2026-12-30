import AppKit
import Carbon.HIToolbox

/// Only active while the user is choosing a single key in Settings.
struct ShortcutCapture: Equatable {
    enum Result: Equatable { case listening, cancel, assign(Shortcut) }

    private(set) var candidate: Shortcut?
    private(set) var conflict = false

    mutating func receive(_ type: NSEvent.EventType, key: Int64, flags: CGEventFlags,
                          isRepeat: Bool = false) -> Result {
        if type == .keyDown && key == kVK_Escape { return .cancel }
        guard !isRepeat else { return .listening }
        guard let shortcut = Shortcut(key: key) else { return .listening }
        if shortcut.isCapsLock && type == .flagsChanged { return .assign(shortcut) }

        let pressed: Bool
        switch type {
        case .flagsChanged where shortcut.isModifier: pressed = shortcut.isPressed(in: flags)
        case .keyDown: pressed = true
        case .keyUp: pressed = false
        default: return .listening
        }
        // Keep the global shortcut suspended through key-up, including repeats.
        if !pressed {
            return candidate == shortcut ? .assign(shortcut) : .listening
        }
        let modifiers = flags.intersection([.maskShift, .maskAlternate, .maskControl, .maskCommand])
        if (candidate != nil && candidate != shortcut) || !modifiers.subtracting(shortcut.flag).isEmpty {
            candidate = nil
            conflict = true
            return .listening
        }
        conflict = false
        candidate = shortcut
        return .listening
    }
}
