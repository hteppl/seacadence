import Carbon.HIToolbox
import CoreGraphics
import Testing
@testable import Seacadence

struct CustomKeyTests {
    @Test(arguments: [kVK_ANSI_A, kVK_ANSI_E, kVK_ANSI_V, kVK_Space, kVK_F12])
    func ordinaryHoldStartsAndFinishesExactlyOnce(_ code: Int) throws {
        let shortcut = try #require(Shortcut(key: Int64(code)))
        var state = KeyState()
        #expect(state.beginOrdinaryHold(shortcut, now: 1) == .start)
        #expect(state.held && !state.idle)
        #expect(state.beginOrdinaryHold(shortcut, now: 1.1) == nil)
        #expect(state.keyStillDown(shortcut: shortcut, flags: [], editKeyDown: false, ordinaryKeyDown: true))
        #expect(!state.keyStillDown(shortcut: shortcut, flags: .maskSecondaryFn, editKeyDown: true, ordinaryKeyDown: false))

        for repeated in [false, true] {
            let down = state.event(.keyDown, key: shortcut.key, flags: [], shortcut: shortcut,
                                   active: true, now: 1.2, isRepeat: repeated)
            #expect(down.action == nil && down.swallow)
        }
        let up = state.event(.keyUp, key: shortcut.key, flags: [], shortcut: shortcut, active: true, now: 2)
        #expect(up.action == .release && up.swallow)
        #expect(state.idle && !state.held)
        #expect(state.pendingRelease == nil)
        let extra = state.event(.keyUp, key: shortcut.key, flags: [], shortcut: shortcut, active: false)
        #expect(extra.action == nil && !extra.swallow)
    }

    @Test(arguments: [kVK_Escape, kVK_ANSI_B])
    func interruptionDiscardsHoldAndConsumesOnlyTheExpectedKeys(_ code: Int) throws {
        let shortcut = try #require(Shortcut(key: Int64(kVK_Space)))
        var state = KeyState()
        _ = state.beginOrdinaryHold(shortcut, now: 0)
        let cancel = state.event(.keyDown, key: Int64(code), flags: [], shortcut: shortcut, active: true)
        #expect(cancel.action == .cancel)
        #expect(cancel.swallow == (code == kVK_Escape))
        let otherUp = state.event(.keyUp, key: Int64(code), flags: [], shortcut: shortcut, active: false)
        #expect(otherUp.action == nil)
        #expect(otherUp.swallow == (code == kVK_Escape))
        let up = state.event(.keyUp, key: shortcut.key, flags: [], shortcut: shortcut, active: false)
        #expect(up.action == nil && up.swallow)
        #expect(state.idle && state.pendingRelease == nil)
    }

    @Test func modifierInterruptsHoldButDoesNotConsumeTheFollowingShortcut() throws {
        let shortcut = try #require(Shortcut(key: Int64(kVK_Space)))
        var state = KeyState()
        _ = state.beginOrdinaryHold(shortcut, now: 0)
        let modifier = state.event(.flagsChanged, key: Int64(kVK_Command), flags: .maskCommand,
                                   shortcut: shortcut, active: true)
        #expect(modifier.action == .cancel && !modifier.swallow)
        let paste = state.event(.keyDown, key: Int64(kVK_ANSI_V), flags: .maskCommand,
                                shortcut: shortcut, active: false)
        #expect(paste.action == nil && !paste.swallow)
        let up = state.event(.keyUp, key: shortcut.key, flags: .maskCommand, shortcut: shortcut, active: false)
        #expect(up.action == nil && up.swallow)
        #expect(state.idle)
    }

    @Test(arguments: [kVK_Control, kVK_RightControl, kVK_Command, kVK_RightCommand])
    func modifierShortcutLeavesControlVAndCommandVAlone(_ code: Int) throws {
        let shortcut = try #require(Shortcut(key: Int64(code)))
        var state = KeyState()
        #expect(state.beginOrdinaryHold(shortcut, now: 0) == nil)
        let start = state.event(.flagsChanged, key: shortcut.key, flags: shortcut.flag,
                                shortcut: shortcut, active: false)
        #expect(start.action == .start && !start.swallow)
        let v = Int64(kVK_ANSI_V)
        let down = state.event(.keyDown, key: v, flags: shortcut.flag, shortcut: shortcut, active: true)
        #expect(down.action == .cancel && !down.swallow)
        let up = state.event(.keyUp, key: v, flags: shortcut.flag, shortcut: shortcut, active: false)
        #expect(up.action == nil && !up.swallow)
        let end = state.event(.flagsChanged, key: shortcut.key, flags: [], shortcut: shortcut, active: false)
        #expect(end.action == nil && !end.swallow)
        #expect(state.idle)
    }

    @Test func modifiedLettersAreNeverDeferred() throws {
        let shortcut = try #require(Shortcut(key: Int64(kVK_ANSI_V)))
        var state = KeyState()
        for flags in [CGEventFlags.maskControl, .maskCommand, .maskAlternate, .maskShift] {
            #expect(!DeferredPress.matches(shortcut, key: shortcut.key, flags: flags, functionDown: false))
            for type in [CGEventType.keyDown, .keyUp] {
                let result = state.event(type, key: shortcut.key, flags: flags, shortcut: shortcut, active: false)
                #expect(result.action == nil && !result.swallow)
            }
        }
        #expect(state.idle)
    }

    @Test(arguments: ReinsertShortcut.allCases)
    func assignedVDoesNotStealReinsertion(_ command: ReinsertShortcut) throws {
        let shortcut = try #require(Shortcut(key: Int64(kVK_ANSI_V)))
        var state = KeyState()
        state.reinsertShortcut = command
        #expect(!DeferredPress.matches(shortcut, key: shortcut.key, flags: command.flags, functionDown: false))
        let down = state.event(.keyDown, key: shortcut.key, flags: command.flags, shortcut: shortcut, active: false)
        #expect(down.action == .reinsert && down.swallow)
        let up = state.event(.keyUp, key: shortcut.key, flags: [], shortcut: shortcut, active: false)
        #expect(up.action == nil && up.swallow)
        #expect(state.beginOrdinaryHold(shortcut, now: 1) == .start)
    }

    @Test func assignedEDoesNotStealSelectionEditing() throws {
        let shortcut = try #require(Shortcut(key: Int64(kVK_ANSI_E)))
        var state = KeyState()
        state.editEnabled = true
        let flags: CGEventFlags = [.maskControl, .maskAlternate]
        #expect(!DeferredPress.matches(shortcut, key: shortcut.key, flags: flags, functionDown: false))
        let down = state.event(.keyDown, key: shortcut.key, flags: flags, shortcut: shortcut, active: false)
        #expect(down.action == .editSelection && down.swallow)
        #expect(state.beginOrdinaryHold(shortcut, now: 1) == nil)
        let up = state.event(.keyUp, key: shortcut.key, flags: flags, shortcut: shortcut, active: true)
        #expect(up.action == .release && up.swallow)
        #expect(state.idle)
    }

    @Test(arguments: [false, true])
    func capsLockActsOnlyOnDistinctTransitions(firstEnabled: Bool) throws {
        let shortcut = try #require(Shortcut(key: Int64(kVK_CapsLock)))
        var state = KeyState()
        #expect(state.beginOrdinaryHold(shortcut, now: 0) == nil)
        func toggle(_ enabled: Bool, active: Bool) -> KeyState.Action? {
            state.event(.flagsChanged, key: shortcut.key, flags: enabled ? .maskAlphaShift : [],
                        shortcut: shortcut, active: active).action
        }
        #expect(toggle(firstEnabled, active: false) == .startLocked)
        #expect(toggle(firstEnabled, active: true) == nil)
        #expect(!state.idle && !state.held)
        #expect(toggle(!firstEnabled, active: true) == .release)
        #expect(toggle(!firstEnabled, active: false) == nil)
        #expect(state.idle && state.pendingRelease == nil)
    }

    @Test(arguments: [kVK_F1, kVK_F12, kVK_F20, kVK_LeftArrow])
    func distinguishesFunctionFlagFromPhysicalFn(_ code: Int) throws {
        let shortcut = try #require(Shortcut(key: Int64(code)))
        let flags: CGEventFlags = [.maskSecondaryFn, .maskNumericPad, .maskAlphaShift]
        #expect(DeferredPress.matches(shortcut, key: shortcut.key, flags: [], functionDown: false))
        #expect(DeferredPress.matches(shortcut, key: shortcut.key, flags: flags, functionDown: false))
        #expect(!DeferredPress.matches(shortcut, key: shortcut.key, flags: flags, functionDown: true))
        #expect(!DeferredPress.matches(shortcut, key: Int64(kVK_Space), flags: [], functionDown: false))
        #expect(!DeferredPress.matches(.fn, key: Shortcut.fn.key, flags: [], functionDown: false))
    }

    @Test func deferredPressRequiresSameProcessAndNonsecureInput() throws {
        // In-memory payload only. No event tap, keyboard state lookup or event delivery.
        let source = try #require(CGEventSource(stateID: .privateState))
        let down = try #require(CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_Space), keyDown: true))
        let press = DeferredPress(down: down, pid: 101)
        #expect(press.valid(frontmost: 101, secure: false))
        #expect(!press.valid(frontmost: 101, secure: true))
        #expect(!press.valid(frontmost: 102, secure: false))
        #expect(!press.valid(frontmost: nil, secure: false))
    }
}
