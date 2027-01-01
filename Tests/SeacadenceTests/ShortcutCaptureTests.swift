import AppKit
import Carbon.HIToolbox
import Testing
@testable import Seacadence

@MainActor
struct ShortcutCaptureTests {
    @Test func capturesEveryAssignablePhysicalKeyAfterRelease() throws {
        for code in Int64(0)...127 where code != kVK_Escape {
            let key = try #require(Shortcut(key: code))
            var capture = ShortcutCapture()
            if key.isCapsLock {
                #expect(capture.receive(.flagsChanged, key: code, flags: key.flag) == .assign(key))
            } else if key.isModifier {
                #expect(capture.receive(.flagsChanged, key: code, flags: []) == .listening)
                #expect(capture.candidate == nil)
                #expect(capture.receive(.flagsChanged, key: code, flags: key.flag) == .listening)
                #expect(capture.candidate == key)
                #expect(capture.receive(.flagsChanged, key: code, flags: []) == .assign(key))
            } else {
                #expect(capture.receive(.keyDown, key: code, flags: []) == .listening)
                #expect(capture.candidate == key)
                #expect(capture.receive(.keyDown, key: code, flags: [], isRepeat: true) == .listening)
                #expect(capture.receive(.keyUp, key: code, flags: []) == .assign(key))
            }
        }
    }

    @Test func rejectsChordsAndCanCancelOrTryAgain() {
        var capture = ShortcutCapture()
        _ = capture.receive(.flagsChanged, key: Int64(kVK_Command), flags: .maskCommand)
        _ = capture.receive(.keyDown, key: Int64(kVK_ANSI_V), flags: .maskCommand)
        #expect(capture.conflict && capture.candidate == nil)
        #expect(capture.receive(.keyUp, key: Int64(kVK_ANSI_V), flags: .maskCommand) == .listening)
        #expect(capture.receive(.flagsChanged, key: Int64(kVK_Command), flags: []) == .listening)
        _ = capture.receive(.flagsChanged, key: Shortcut.fn.key, flags: .maskSecondaryFn)
        #expect(!capture.conflict && capture.candidate == .fn)
        #expect(capture.receive(.keyDown, key: Int64(kVK_Escape), flags: .maskSecondaryFn) == .cancel)
    }

    // Exercise AppKit's local monitor without installing a session tap or sending
    // events to other apps. This window is never made visible.
    @Test func localSettingsRecorderCommitsOnceAndPreservesEsc() throws {
        _ = NSApplication.shared
        let suite = "Seacadence.test." + UUID().uuidString
        let store = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            store.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let model = AppModel(preferences: Preferences(language: .uk), activity: ActivityStore(directory: directory),
                             settingsStore: store)
        defer { model.endKeyCapture() }
        func send(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                         timestamp: 0, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                         isARepeat: false, keyCode: UInt16(code)))
            NSApplication.shared.sendEvent(event)
        }
        model.beginKeyCapture()
        try send(.flagsChanged, kVK_Control, .control)
        let control = try #require(Shortcut(key: Int64(kVK_Control)))
        #expect(model.keyCapture?.candidate == control)
        #expect(model.preferences.shortcut == .fn)
        try send(.flagsChanged, kVK_Control)
        #expect(model.keyCapture == nil)
        #expect(Preferences.load(from: store).shortcut == control)
        #expect(Preferences.load(from: store).language == .uk)
        model.beginKeyCapture()
        try send(.keyDown, kVK_Escape)
        #expect(model.keyCapture == nil && model.preferences.shortcut == control)
        model.beginKeyCapture()
        try send(.keyDown, kVK_Space)
        try send(.keyUp, kVK_Space)
        #expect(Preferences.load(from: store).shortcut.key == kVK_Space)
        #expect(!model.dictation.busy)
        model.endKeyCapture(choosing: .fn)
        #expect(Preferences.load(from: store).shortcut == .fn)
    }

    private func listener(_ code: Int) throws -> HotKey {
        let hotKey = HotKey()
        hotKey.shortcut = try #require(Shortcut(key: Int64(code)))
        hotKey.frontmostPID = { 101 }
        hotKey.secureInput = { false }
        hotKey.physicallyDown = { _ in true }
        return hotKey
    }

    private func key(_ code: Int, down: Bool = true, flags: CGEventFlags = []) throws -> CGEvent {
        let source = try #require(CGEventSource(stateID: .privateState))
        let event = try #require(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down))
        event.flags = flags
        event.setIntegerValueField(.eventSourceUnixProcessID, value: 101)
        return event
    }

    @Test func secureInputBeginningAfterKeyDownPreventsRecording() async throws {
        let hotKey = try listener(kVK_Function)
        defer { hotKey.handle = { _ in }; hotKey.reset() }
        var actions: [KeyState.Action] = []
        hotKey.handle = { actions.append($0) }
        let event = try key(kVK_Function, flags: .maskSecondaryFn)
        _ = hotKey.receive(.flagsChanged, event: event) { _ in Issue.record("Unexpected replay") }
        hotKey.secureInput = { true }
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        #expect(actions == [.cancel])
    }

    @Test(arguments: [true, false])
    func onlyOurMarkedInputBypassesFnAndManualInputPrecedesCancellation(foreignPID: Bool) throws {
        let hotKey = try listener(kVK_Function)
        defer { hotKey.handle = { _ in }; hotKey.reset() }
        var events: [String] = []
        hotKey.externalInput = { events.append($0 ? "mouse" : "key") }
        hotKey.handle = { events.append($0 == .cancel ? "cancel" : "unexpected") }
        func send(_ type: CGEventType, _ event: CGEvent) {
            let swallowed = hotKey.receive(type, event: event) { _ in Issue.record("Unexpected replay") }
            #expect(!swallowed)
        }
        send(.flagsChanged, try key(kVK_Function, flags: .maskSecondaryFn))
        hotKey.active = { true }
        for code in [kVK_ANSI_V, kVK_Delete] {
            for down in [true, false] {
                let event = try key(code, down: down, flags: code == kVK_ANSI_V ? .maskCommand : [])
                event.setIntegerValueField(.eventSourceUserData, value: HotKey.insertionMarker)
                event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()))
                send(down ? .keyDown : .keyUp, event)
            }
        }
        #expect(events.isEmpty)
        let other = try key(kVK_Delete)
        other.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(getpid()) + (foreignPID ? 1 : 0))
        if foreignPID { other.setIntegerValueField(.eventSourceUserData, value: HotKey.insertionMarker) }
        send(.keyDown, other)
        #expect(events == ["key", "cancel"])
    }

    @Test func handsFreeReportsClicksAndUnconsumedKeysButNotEscape() throws {
        let hotKey = try listener(kVK_CapsLock)
        defer { hotKey.handle = { _ in }; hotKey.reset() }
        var inputs: [Bool] = []
        var actions: [KeyState.Action] = []
        hotKey.externalInput = { inputs.append($0) }
        hotKey.handle = { actions.append($0) }
        func send(_ type: CGEventType, _ event: CGEvent) -> Bool {
            hotKey.receive(type, event: event) { _ in Issue.record("Unexpected replay") }
        }
        let arrow = try key(kVK_LeftArrow)
        #expect(!send(.keyDown, arrow))
        #expect(try !send(.flagsChanged, key(kVK_CapsLock, flags: .maskAlphaShift)))
        hotKey.active = { true }
        let source = try #require(CGEventSource(stateID: .privateState))
        for (type, button) in [(CGEventType.leftMouseDown, CGMouseButton.left),
                               (.rightMouseDown, .right), (.otherMouseDown, .center)] {
            let click = try #require(CGEvent(mouseEventSource: source, mouseType: type,
                                            mouseCursorPosition: .zero, mouseButton: button))
            #expect(!send(type, click))
        }
        #expect(!send(.keyDown, arrow))
        arrow.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(!send(.keyDown, arrow))
        #expect(try !send(.keyUp, key(kVK_LeftArrow, down: false)))
        #expect(try !send(.keyDown, key(kVK_ANSI_A)))
        #expect(actions.isEmpty)
        #expect(try send(.keyDown, key(kVK_Escape)))
        #expect(inputs == [true, true, true, false, false, false])
        #expect(actions == [.cancel])
    }

    @Test func ordinaryTapsGoBackBeforeTheNextInputAndNeverCrossApps() throws {
        let hotKey = try listener(kVK_Space)
        var replayed: [Int64] = []
        func send(_ type: CGEventType, _ code: Int) throws -> Bool {
            let event = try key(code, down: type == .keyDown)
            return hotKey.receive(type, event: event) { replayed.append($0.getIntegerValueField(.keyboardEventKeycode)) }
        }
        for _ in 0..<2 {
            #expect(try send(.keyDown, kVK_Space))
            #expect(try !send(.keyUp, kVK_Space))
        }
        #expect(try send(.keyDown, kVK_Space))
        #expect(try !send(.keyDown, kVK_ANSI_A))
        #expect(try !send(.keyUp, kVK_Space))
        #expect(replayed == Array(repeating: Int64(kVK_Space), count: 3))
        #expect(try send(.keyDown, kVK_Space))
        hotKey.frontmostPID = { 202 }
        #expect(try !send(.keyUp, kVK_Space))
        #expect(try send(.keyDown, kVK_Space))
        hotKey.secureInput = { true }
        #expect(try !send(.keyUp, kVK_Space))
        #expect(try !send(.keyDown, kVK_Space))
        #expect(replayed.count == 3)
    }

    @Test func actualHoldTimerEatsRepeatsAndNeverTypesTheKey() async throws {
        let hotKey = try listener(kVK_ANSI_A)
        defer { hotKey.handle = { _ in }; hotKey.reset() }
        hotKey.externalInput = { _ in Issue.record("The held shortcut was reported as external input") }
        var actions: [KeyState.Action] = []
        let down = try key(kVK_ANSI_A)
        let up = try key(kVK_ANSI_A, down: false)
        func send(_ type: CGEventType, _ event: CGEvent) -> Bool {
            hotKey.receive(type, event: event) { _ in Issue.record("Dictation key leaked") }
        }
        // The test listener has no live recorder. Finish from the start callback
        // before its failed-start watchdog can reset the gesture on a busy run loop.
        hotKey.handle = { action in
            actions.append(action)
            if action == .start && actions.count == 1 {
                hotKey.active = { true }
                #expect(send(.keyDown, down))
                #expect(send(.keyUp, up))
            }
        }
        #expect(send(.keyDown, down))
        down.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        #expect(send(.keyDown, down))
        #expect(actions.isEmpty)
        for _ in 0..<200 where actions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        #expect(actions == [.start, .release])
    }

    @Test func modifierChordNeverStartsAudioAndCapturePausesHotKey() async throws {
        let hotKey = try listener(kVK_Control)
        var actions: [KeyState.Action] = []
        hotKey.handle = { actions.append($0) }
        let ctrl = try key(kVK_Control, flags: .maskControl)
        let v = try key(kVK_ANSI_V, flags: .maskControl)
        let release = try key(kVK_Control, down: false)
        func send(_ type: CGEventType, _ event: CGEvent) -> Bool {
            hotKey.receive(type, event: event) { _ in Issue.record("Unexpected replay") }
        }
        #expect(!send(.flagsChanged, ctrl))
        #expect(!send(.keyDown, v))
        #expect(!send(.flagsChanged, release))
        hotKey.paused = true
        #expect(!send(.flagsChanged, ctrl))
        #expect(!send(.flagsChanged, release))
        try await Task.sleep(for: .milliseconds(250))
        #expect(!actions.contains(.start))
        #expect(!actions.contains(.startLocked))
    }

    @Test(arguments: [true, false])
    func controlStartsOnceOnHoldOrDoubleTap(doubleTap: Bool) async throws {
        let hotKey = try listener(kVK_RightControl)
        defer { hotKey.handle = { _ in }; hotKey.reset() }
        var actions: [KeyState.Action] = []
        let down = try key(kVK_RightControl, flags: .maskControl)
        let up = try key(kVK_RightControl, down: false)
        let stop = try key(kVK_RightControl, flags: .maskControl)
        stop.timestamp = down.timestamp + 500_000_000
        let release = try key(kVK_RightControl, down: false)
        release.timestamp = stop.timestamp + 50_000_000
        func send(_ event: CGEvent) {
            let swallowed = hotKey.receive(.flagsChanged, event: event) { _ in Issue.record("Unexpected replay") }
            #expect(!swallowed)
        }
        // Use the event timestamps for gesture duration, independent of concurrent
        // AppKit preview rendering or a delayed resumption of the test task.
        hotKey.handle = { action in
            actions.append(action)
            guard actions.count == 1, action == (doubleTap ? .startLocked : .start) else { return }
            if doubleTap { send(stop) }
            send(release)
        }
        send(down)
        if doubleTap {
            send(up)
            send(down)
            send(up)
        }
        for _ in 0..<200 where actions.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        #expect(actions == [doubleTap ? .startLocked : .start, .release])
    }

    @Test func focusChangeCancelsDeferredControl() async throws {
        let hotKey = try listener(kVK_Control)
        hotKey.handle = { _ in Issue.record("Shortcut crossed apps") }
        let down = try key(kVK_Control, flags: .maskControl)
        _ = hotKey.receive(.flagsChanged, event: down) { _ in Issue.record("Unexpected replay") }
        hotKey.frontApplicationChanged()
        try await Task.sleep(for: .milliseconds(250))
    }
}
