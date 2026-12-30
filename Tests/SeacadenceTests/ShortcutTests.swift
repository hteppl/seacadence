import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Testing
@testable import Seacadence

struct ShortcutTests {
    @Test func releasingRightOptionWhileLeftIsHeld() {
        let left = CGEventFlags(rawValue: UInt64(NX_DEVICELALTKEYMASK))
        let right = CGEventFlags(rawValue: UInt64(NX_DEVICERALTKEYMASK))
        #expect(Shortcut.rightOption.isPressed(in: [.maskAlternate, left, right]))
        #expect(!Shortcut.rightOption.isPressed(in: [.maskAlternate, left]))
    }

    @Test(arguments: Shortcut.modifierKeys)
    func holdAndRelease(_ shortcut: Shortcut) {
        var state = KeyState()
        let key = shortcut.key
        #expect(state.event(.flagsChanged, key: key, flags: shortcut.flag, shortcut: shortcut, active: false, now: 0).action == .start)
        #expect(state.event(.flagsChanged, key: key, flags: shortcut.flag, shortcut: shortcut, active: true).action == nil)
        #expect(state.event(.flagsChanged, key: key, flags: [], shortcut: shortcut, active: true, now: 1).action == .release)
        #expect(state.event(.flagsChanged, key: key, flags: [], shortcut: shortcut, active: true).action == nil)
    }

    @Test func escapeCancelsRecordingAndProcessingOnly() {
        var state = KeyState()
        let escape = Int64(kVK_Escape)
        #expect(!state.event(.keyDown, key: escape, flags: [], shortcut: .fn, active: false).swallow)
        let fn = Shortcut.fn
        _ = state.event(.flagsChanged, key: fn.key, flags: fn.flag, shortcut: fn, active: false)
        let result = state.event(.keyDown, key: escape, flags: fn.flag, shortcut: fn, active: true)
        #expect(result.action == .cancel && result.swallow)
        #expect(state.event(.keyUp, key: escape, flags: fn.flag, shortcut: fn, active: false).swallow)
        #expect(state.event(.flagsChanged, key: fn.key, flags: [], shortcut: fn, active: false).action == nil)
        #expect(state.event(.keyDown, key: escape, flags: [], shortcut: fn, active: true).action == .cancel)
    }

    @Test func fnCombinationDoesNotInsert() {
        var state = KeyState()
        let fn = Shortcut.fn
        _ = state.event(.flagsChanged, key: fn.key, flags: fn.flag, shortcut: fn, active: false)
        let result = state.event(.keyDown, key: Int64(kVK_LeftArrow), flags: fn.flag, shortcut: fn, active: true)
        #expect(result.action == .cancel && !result.swallow)
        #expect(state.event(.flagsChanged, key: fn.key, flags: [], shortcut: fn, active: true).action == nil)
    }

    @Test(arguments: Shortcut.modifierKeys)
    func doubleTapKeepsTheOriginalRecordingUntilThirdPress(_ shortcut: Shortcut) {
        var state = KeyState()
        func press(_ down: Bool, at time: TimeInterval) -> KeyState.Action? {
            state.event(.flagsChanged, key: shortcut.key, flags: down ? shortcut.flag : [],
                        shortcut: shortcut, active: time > 0, now: time).action
        }
        #expect(press(true, at: 0) == .start)
        #expect(press(false, at: 0.1) == nil)
        #expect(state.releaseIfDue(at: 0.15) == nil)
        #expect(press(true, at: 0.2) == .handsFree)
        #expect(press(false, at: 0.3) == nil)
        #expect(state.releaseIfDue(at: 2) == nil)
        #expect(state.keyStillDown(shortcut: shortcut, flags: [], editKeyDown: false))
        let typing = state.event(.keyDown, key: Int64(kVK_ANSI_V), flags: [], shortcut: shortcut, active: true)
        #expect(typing.action == nil && !typing.swallow)
        #expect(press(true, at: 3) == .release)
        #expect(press(false, at: 3.1) == nil)
        #expect(state.releaseIfDue(at: 5) == nil)
    }

    @Test func singleTapExpiresOnceOrReleasesImmediatelyWhenDisabled() {
        for enabled in [true, false] {
            var state = KeyState()
            state.handsFreeEnabled = enabled
            let key = Shortcut.fn.key
            _ = state.event(.flagsChanged, key: key, flags: .maskSecondaryFn, shortcut: .fn, active: false, now: 0)
            let result = state.event(.flagsChanged, key: key, flags: [], shortcut: .fn, active: true, now: 0.1)
            #expect(result.action == (enabled ? nil : .release))
            #expect(state.releaseIfDue(at: 0.2) == nil)
            #expect(state.releaseIfDue(at: 0.4) == (enabled ? .release : nil))
            #expect(state.releaseIfDue(at: 0.5) == nil)
        }
    }

    @Test(arguments: [false, true])
    func escapeDiscardsTapAndHandsFree(alreadyLatched: Bool) {
        var state = KeyState()
        let key = Shortcut.fn.key
        _ = state.event(.flagsChanged, key: key, flags: .maskSecondaryFn, shortcut: .fn, active: false, now: 0)
        _ = state.event(.flagsChanged, key: key, flags: [], shortcut: .fn, active: true, now: 0.1)
        if alreadyLatched {
            _ = state.event(.flagsChanged, key: key, flags: .maskSecondaryFn, shortcut: .fn, active: true, now: 0.2)
            _ = state.event(.flagsChanged, key: key, flags: [], shortcut: .fn, active: true, now: 0.3)
        }
        let escape = state.event(.keyDown, key: Int64(kVK_Escape), flags: [], shortcut: .fn, active: true)
        #expect(escape.action == .cancel && escape.swallow)
        #expect(state.releaseIfDue(at: 1) == nil)
        #expect(state.event(.flagsChanged, key: key, flags: .maskSecondaryFn, shortcut: .fn, active: false).action == .start)
    }

    @Test func interveningInputAndTapResetInvalidatePendingRelease() {
        for reset in [true, false] {
            var state = KeyState()
            state.editEnabled = true
            let key = Shortcut.fn.key
            _ = state.event(.flagsChanged, key: key, flags: .maskSecondaryFn, shortcut: .fn, active: false, now: 0)
            #expect(!state.keyStillDown(shortcut: .fn, flags: [], editKeyDown: false))
            _ = state.event(.flagsChanged, key: key, flags: [], shortcut: .fn, active: true, now: 0.1)
            if reset {
                state.reset()
                #expect(state.editEnabled)
            } else {
                let type = state.event(.keyDown, key: Int64(kVK_ANSI_A), flags: [], shortcut: .fn, active: true)
                #expect(type.action == .cancel && !type.swallow)
            }
            #expect(state.releaseIfDue(at: 1) == nil)
        }
    }

    @Test(arguments: ReinsertShortcut.allCases)
    func reinsertRequiresExactModifiersAndConsumesRepeats(_ shortcut: ReinsertShortcut) {
        var state = KeyState()
        state.reinsertShortcut = shortcut
        let key = Int64(kVK_ANSI_V)
        let flags = shortcut.flags
        for other in [CGEventFlags(), .maskCommand, flags.union(.maskAlternate), flags.union(.maskSecondaryFn)] {
            let press = state.event(.keyDown, key: key, flags: other, shortcut: .fn, active: false)
            #expect(press.action == nil && !press.swallow)
        }
        #expect(!state.event(.keyDown, key: key, flags: flags, shortcut: .fn, active: true).swallow)
        let press = state.event(.keyDown, key: key, flags: flags, shortcut: .fn, active: false)
        #expect(press.action == .reinsert && press.swallow)
        let duplicate = state.event(.keyDown, key: key, flags: flags, shortcut: .fn, active: false)
        #expect(duplicate.action == nil && duplicate.swallow)
        let repeated = state.event(.keyDown, key: key, flags: flags, shortcut: .fn, active: false, isRepeat: true)
        #expect(repeated.action == nil && repeated.swallow)
        #expect(state.event(.keyUp, key: key, flags: [], shortcut: .fn, active: false).swallow)
        state.reinsertEnabled = false
        let disabled = state.event(.keyDown, key: key, flags: flags, shortcut: .fn, active: false)
        #expect(disabled.action == nil && !disabled.swallow)
    }

    @Test(arguments: [false, true])
    func editEndsOnceOnFirstRelease(modifierFirst: Bool) {
        var state = KeyState()
        let key = Int64(kVK_ANSI_E)
        let flags: CGEventFlags = [.maskControl, .maskAlternate]
        let disabled = state.event(.keyDown, key: key, flags: flags, shortcut: .fn, active: false)
        #expect(disabled.action == nil && !disabled.swallow)
        state.editEnabled = true
        let press = state.event(.keyDown, key: key, flags: flags, shortcut: .fn, active: false)
        #expect(press.action == .editSelection && press.swallow)
        #expect(state.keyStillDown(shortcut: .fn, flags: flags, editKeyDown: true))
        #expect(!state.keyStillDown(shortcut: .fn, flags: flags, editKeyDown: false))
        #expect(!state.keyStillDown(shortcut: .fn, flags: .maskAlternate, editKeyDown: true))
        let repeated = state.event(.keyDown, key: key, flags: flags, shortcut: .fn, active: true, isRepeat: true)
        #expect(repeated.action == nil && repeated.swallow)
        if modifierFirst {
            let modifier = state.event(.flagsChanged, key: Int64(kVK_Option), flags: .maskControl, shortcut: .fn, active: true)
            #expect(modifier.action == .release && !modifier.swallow)
        }
        let up = state.event(.keyUp, key: key, flags: flags, shortcut: .fn, active: true)
        #expect(up.action == (modifierFirst ? nil : .release) && up.swallow)
        #expect(state.pendingRelease == nil)
    }

    @Test func rightOptionEditAndEscapeDoNotRestartDictation() {
        var state = KeyState()
        state.editEnabled = true
        let option = Shortcut.rightOption
        let flags: CGEventFlags = [.maskControl, .maskAlternate]
        let combo = state.event(.flagsChanged, key: option.key, flags: flags, shortcut: option, active: false)
        #expect(combo.action == nil && !combo.swallow)
        let key = Int64(kVK_ANSI_E)
        #expect(state.event(.keyDown, key: key, flags: flags, shortcut: option, active: false).action == .editSelection)
        #expect(state.event(.keyDown, key: Int64(kVK_Escape), flags: flags, shortcut: option, active: true).action == .cancel)
        let up = state.event(.keyUp, key: key, flags: flags, shortcut: option, active: false)
        #expect(up.swallow && up.action == nil)
        #expect(state.event(.flagsChanged, key: option.key, flags: .maskControl, shortcut: option, active: false).action == nil)
    }
}
