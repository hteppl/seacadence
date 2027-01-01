import AppKit
import Carbon.HIToolbox

enum ReinsertShortcut: String, CaseIterable, Codable, Sendable {
    case controlCommandV, controlShiftV

    var title: String { self == .controlCommandV ? "⌃⌘V" : "⌃⇧V" }
    var flags: CGEventFlags { self == .controlCommandV ? [.maskControl, .maskCommand] : [.maskControl, .maskShift] }
}

struct KeyState {
    enum Action { case start, startLocked, release, cancel, handsFree, reinsert, editSelection }
    private enum Mode: Equatable {
        case idle, holding(since: TimeInterval), waiting(until: TimeInterval), handsFree, editing
    }

    var handsFreeEnabled = true
    var reinsertEnabled = true
    var editEnabled = false
    var reinsertShortcut = ReinsertShortcut.controlCommandV

    private static let modifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]
    private static let editFlags: CGEventFlags = [.maskControl, .maskAlternate]
    private var mode = Mode.idle
    private(set) var held = false
    private var swallowed: Set<Int64> = []
    private var capsLockState: Bool?

    var idle: Bool { mode == .idle && !held }

    mutating func beginOrdinaryHold(_ shortcut: Shortcut, now: TimeInterval) -> Action? {
        guard idle, !shortcut.isModifier else { return nil }
        mode = .holding(since: now)
        held = true
        swallowed.insert(shortcut.key)
        return .start
    }

    var pendingRelease: TimeInterval? {
        if case .waiting(let deadline) = mode { return deadline }
        return nil
    }

    mutating func releaseIfDue(at time: TimeInterval) -> Action? {
        guard let deadline = pendingRelease, time >= deadline else { return nil }
        mode = .idle
        return .release
    }

    mutating func reset(keepKeyUps: Bool = false) {
        mode = .idle
        held = false
        capsLockState = nil
        if !keepKeyUps { swallowed.removeAll() }
    }

    func keyStillDown(shortcut: Shortcut, flags: CGEventFlags, editKeyDown: @autoclosure () -> Bool,
                      ordinaryKeyDown: @autoclosure () -> Bool = false) -> Bool {
        switch mode {
        case .holding: shortcut.isModifier ? shortcut.isPressed(in: flags) : ordinaryKeyDown()
        case .editing: flags.isSuperset(of: Self.editFlags) && editKeyDown()
        default: true
        }
    }

    mutating func event(_ type: CGEventType, key: Int64, flags: CGEventFlags, shortcut: Shortcut,
                        active: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime,
                        isRepeat: Bool = false) -> (action: Action?, swallow: Bool) {
        let modifiers = flags.intersection(Self.modifiers)
        if type == .keyUp, swallowed.remove(key) != nil {
            if !shortcut.isModifier, key == shortcut.key, held {
                held = false
                if case .holding = mode {
                    mode = .idle
                    return (.release, true)
                }
            }
            if key == kVK_ANSI_E, mode == .editing {
                mode = .idle
                return (.release, true)
            }
            return (nil, true)
        }

        if type == .keyDown {
            // Pair consumed downs with their repeats and ups, even if a modifier was released first.
            if isRepeat { return (nil, swallowed.contains(key)) }
            if !shortcut.isModifier, held, key == shortcut.key { return (nil, true) }
            if swallowed.contains(key), (key == kVK_ANSI_V && modifiers == reinsertShortcut.flags)
                || (key == kVK_ANSI_E && mode == .editing) {
                return (nil, true)
            }
            swallowed.remove(key)
            if key == kVK_Escape, mode != .idle || active {
                mode = .idle
                swallowed.insert(key)
                return (.cancel, true)
            }
            if mode == .idle, !active {
                if reinsertEnabled, key == kVK_ANSI_V, modifiers == reinsertShortcut.flags {
                    swallowed.insert(key)
                    return (.reinsert, true)
                }
                if editEnabled, key == kVK_ANSI_E, modifiers == Self.editFlags {
                    swallowed.insert(key)
                    mode = .editing
                    return (.editSelection, true)
                }
            }
            // Let the editor receive ordinary typing and Fn/Option combinations.
            if mode != .idle, mode != .handsFree || held {
                mode = .idle
                return (.cancel, false)
            }
            return (nil, false)
        }

        guard type == .flagsChanged else { return (nil, false) }
        // Caps Lock reports a toggle, so use successive transitions to start and stop.
        if shortcut.isCapsLock, key == shortcut.key {
            let enabled = flags.contains(.maskAlphaShift)
            guard capsLockState != enabled else { return (nil, false) }
            capsLockState = enabled
            if mode == .handsFree {
                mode = .idle
                return (.release, false)
            }
            if idle, !active, modifiers.isEmpty {
                mode = .handsFree
                return (.startLocked, false)
            }
            return (nil, false)
        }
        if shortcut.isModifier, key == shortcut.key {
            let down = shortcut.isPressed(in: flags)
            guard held != down else { return (nil, false) }
            held = down
        }
        if mode == .editing {
            guard modifiers != Self.editFlags else { return (nil, false) }
            mode = .idle
            return (modifiers.isSuperset(of: Self.editFlags) ? .cancel : .release, false)
        }
        if shortcut.isModifier, key == shortcut.key, held, modifiers == shortcut.flag {
            switch mode {
            case .idle where !active:
                mode = .holding(since: now)
                return (.start, false)
            case .waiting(let deadline) where handsFreeEnabled && now < deadline:
                mode = .handsFree
                return (.handsFree, false)
            case .handsFree:
                mode = .idle
                return (.release, false)
            default:
                break
            }
        }
        if shortcut.isModifier, key == shortcut.key, !held, case .holding(let since) = mode {
            // Keep the first session open only for a quick tap. Normal holds finish immediately.
            if handsFreeEnabled, now - since < 0.20 {
                mode = .waiting(until: now + 0.25)
                return (nil, false)
            }
            mode = .idle
            return (.release, false)
        }
        if case .holding = mode, modifiers != shortcut.flag {
            mode = .idle
            return (.cancel, false)
        }
        if pendingRelease != nil {
            mode = .idle
            return (.cancel, false)
        }
        return (nil, false)
    }
}

/// Only buffer the assigned key. A tap (or another key pressed before the
/// threshold) goes back into the same event stream before the next event.
struct DeferredPress {
    static let delay: TimeInterval = 0.30
    let down: CGEvent
    let pid: pid_t

    static func matches(_ shortcut: Shortcut, key: Int64, flags: CGEventFlags,
                        functionDown: @autoclosure () -> Bool) -> Bool {
        guard !shortcut.isModifier, key == shortcut.key,
              flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand]).isEmpty
        else { return false }
        // Arrows and F-keys can have the function flag even without a physical Fn press.
        return !flags.contains(.maskSecondaryFn) || !functionDown()
    }

    func valid(frontmost: pid_t?, secure: Bool) -> Bool { frontmost == pid && !secure }
}

/// Installed on the main run loop only after the user has granted Accessibility.
@MainActor
final class HotKey {
    nonisolated static let insertionMarker: Int64 = 0x5345_4143_4144_454E

    var shortcut = Shortcut.fn
    var paused = false {
        didSet {
            if paused {
                keys.reset()
                invalidate(notify: false)
            }
        }
    }
    var handsFreeEnabled: Bool {
        get { keys.handsFreeEnabled }
        set { keys.handsFreeEnabled = newValue }
    }
    var reinsertEnabled: Bool {
        get { keys.reinsertEnabled }
        set { keys.reinsertEnabled = newValue }
    }
    var editEnabled: Bool {
        get { keys.editEnabled }
        set { keys.editEnabled = newValue }
    }
    var reinsertShortcut: ReinsertShortcut {
        get { keys.reinsertShortcut }
        set { keys.reinsertShortcut = newValue }
    }
    var active: () -> Bool = { false }
    var handle: (KeyState.Action) -> Void = { _ in }
    var externalInput: (_ mouse: Bool) -> Void = { _ in }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var keys = KeyState()
    private var generation = 0
    private var watchdog: Timer?
    private var tapTimer: Timer?
    private var missedRelease = false
    private var deferred: DeferredPress?
    private var holdTimer: Timer?
    private var modifierTimer: Timer?

    // Replaceable in offscreen tests. No test needs an actual global event tap.
    var frontmostPID: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var secureInput: () -> Bool = { IsSecureEventInputEnabled() }
    var physicallyDown: (CGKeyCode) -> Bool = { CGEventSource.keyState(.hidSystemState, key: $0) }

    var installed: Bool { tap != nil }

    func install() -> Bool {
        guard tap == nil else { return true }
        let events: [CGEventType] = [.flagsChanged, .keyDown, .keyUp, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let mask: CGEventMask = events.reduce(0) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { proxy, type, event, context in
                let listener = Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue()
                let swallow = MainActor.assumeIsolated {
                    listener.receive(type, event: event) { $0.tapPostEvent(proxy) }
                }
                return swallow ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else { return false }
        self.tap = tap
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func receive(_ type: CGEventType, event: CGEvent, replay: (CGEvent) -> Void) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reset()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard !paused else { return false }
        let keyboard = type == .keyDown || type == .keyUp || type == .flagsChanged
        // Let our own insertion events reach the editor without affecting the gesture.
        if keyboard, event.getIntegerValueField(.eventSourceUserData) == Self.insertionMarker,
           event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) { return false }
        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown, active() {
            externalInput(true)
        }
        if !keyboard && deferred == nil { return false }
        let key = keyboard ? event.getIntegerValueField(.keyboardEventKeycode) : -1
        let isRepeat = type == .keyDown && event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        if let deferred {
            let sameDown = type == .keyDown && key == shortcut.key
            if sameDown && isRepeat { return true }
            clearDeferred()
            if !sameDown, deferred.valid(frontmost: frontmostPID(), secure: secureInput()) {
                replay(deferred.down)
            }
        }
        guard keyboard else { return false }
        // Opening the microphone can delay delivery of the first key-up.
        // Measure the hold using the event timestamps, not the processing time.
        let time = event.timestamp == 0 ? ProcessInfo.processInfo.systemUptime : Double(event.timestamp) / 1e9
        if type == .keyDown, !isRepeat, keys.idle,
           DeferredPress.matches(shortcut, key: key, flags: event.flags, functionDown:
                physicallyDown(CGKeyCode(kVK_Function))),
           !active(), !secureInput(),
           event.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()),
           let pid = frontmostPID(),
           let down = event.copy() {
            deferPress(DeferredPress(down: down, pid: pid), since: time)
            return true
        }
        let isActive = active()
        let result = keys.event(type, key: key, flags: event.flags, shortcut: shortcut,
                                active: isActive, now: time, isRepeat: isRepeat)
        // A key passed to the editor can move its cursor even in hands-free mode.
        // Invalidate the draft before dispatching a possible cancellation.
        if isActive, type == .keyDown, !result.swallow, key != kVK_Escape { externalInput(false) }
        if let action = result.action { dispatch(action) }
        scheduleTapRelease()
        return result.swallow
    }

    private func deferPress(_ press: DeferredPress, since time: TimeInterval) {
        deferred = press
        let delay = max(0, time + DeferredPress.delay - ProcessInfo.processInfo.systemUptime)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let press = self.deferred else { return }
                guard press.valid(frontmost: self.frontmostPID(), secure: self.secureInput()), !self.active() else {
                    self.clearDeferred()
                    return
                }
                // A short key-up may already be queued behind a busy main loop.
                // Leave the down available for the key-up callback to replay.
                guard self.physicallyDown(CGKeyCode(self.shortcut.key)) else {
                    let expiry = Timer(timeInterval: 0.1, repeats: false) { [weak self] _ in
                        MainActor.assumeIsolated { self?.clearDeferred() }
                    }
                    self.holdTimer = expiry
                    RunLoop.main.add(expiry, forMode: .common)
                    return
                }
                self.clearDeferred()
                if let action = self.keys.beginOrdinaryHold(self.shortcut, now: time) { self.dispatch(action) }
            }
        }
        holdTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func frontApplicationChanged() {
        clearDeferred()
        if modifierTimer != nil {
            keys.reset(keepKeyUps: true)
            invalidate(notify: false)
        }
    }

    private func clearDeferred() {
        holdTimer?.invalidate()
        holdTimer = nil
        deferred = nil
    }

    private func scheduleTapRelease() {
        guard let deadline = keys.pendingRelease else {
            tapTimer?.invalidate()
            tapTimer = nil
            return
        }
        guard tapTimer == nil else { return }
        let delay = max(0, deadline - ProcessInfo.processInfo.systemUptime)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.tapTimer = nil
                if let action = self.keys.releaseIfDue(at: ProcessInfo.processInfo.systemUptime) {
                    self.dispatch(action)
                } else {
                    self.scheduleTapRelease()
                }
            }
        }
        tapTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func dispatch(_ action: KeyState.Action) {
        if action == .cancel {
            // Invalidate queued starts and finishes before any callback can deliver text.
            invalidate(notify: modifierTimer == nil)
            return
        }
        // Avoid opening the microphone on every Shift, Control or Command chord.
        // Keep the original Fn and Right Option gestures immediate.
        if action == .start, shortcut.isModifier, shortcut != .fn, shortcut != .rightOption {
            let pid = frontmostPID()
            let timer = Timer(timeInterval: 0.16, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.keys.held else { return }
                    self.modifierTimer = nil
                    guard self.frontmostPID() == pid, !self.secureInput() else { self.reset(); return }
                    self.enqueue(.start)
                }
            }
            modifierTimer = timer
            RunLoop.main.add(timer, forMode: .common)
            return
        }
        if let modifierTimer {
            modifierTimer.invalidate()
            self.modifierTimer = nil
            if action == .release { return }
            if action == .handsFree { enqueue(.startLocked); return }
        }
        enqueue(action)
    }

    private func enqueue(_ action: KeyState.Action) {
        if action == .start || action == .startLocked || action == .editSelection { monitorRelease() }
        if action == .release { watchdog?.invalidate() }

        // Leave the tap before opening audio or making AX requests. A queued command must
        // never pick up a different foreground process as its original destination.
        let requiresFocus = action == .start || action == .startLocked || action == .editSelection || action == .reinsert
        let pid = requiresFocus ? frontmostPID() : nil
        let expected = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == expected else { return }
            // Secure input may begin between the event tap and this callback.
            // Check before starting audio or delivering a queued release.
            if secureInput() || (requiresFocus && (pid == nil || frontmostPID() != pid)) {
                reset()
                return
            }
            handle(action)
        }
    }

    private func monitorRelease() {
        // If secure input or a disconnected keyboard swallows key-up, fail closed.
        watchdog?.invalidate()
        missedRelease = false
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.active() {
                    // A failed start must not leave the shortcut latched or erase its error.
                    self.keys.reset(keepKeyUps: true)
                    self.invalidate(notify: false)
                    return
                }
                let down = self.keys.keyStillDown(
                    shortcut: self.shortcut, flags: CGEventSource.flagsState(.combinedSessionState),
                    editKeyDown: CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_ANSI_E)),
                    ordinaryKeyDown: self.physicallyDown(CGKeyCode(self.shortcut.key))
                )
                if (!down && self.missedRelease) || !AXIsProcessTrusted() || self.secureInput() {
                    self.reset()
                }
                self.missedRelease = !down
            }
        }
        watchdog = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func invalidate(notify: Bool = true) {
        generation += 1
        clearDeferred()
        modifierTimer?.invalidate()
        modifierTimer = nil
        tapTimer?.invalidate()
        tapTimer = nil
        watchdog?.invalidate()
        watchdog = nil
        if notify { handle(.cancel) }
    }

    func reset() {
        keys.reset()
        invalidate()
    }

    func uninstall() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        reset()
    }
}
