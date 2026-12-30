import Carbon.HIToolbox
import CoreGraphics
import Foundation
import IOKit.hidsystem
import Testing
@testable import Seacadence

struct ShortcutKeyTests {
    @Test func acceptsSevenBitCodesExceptEscape() throws {
        #expect(Shortcut(key: -1) == nil)
        #expect(Shortcut(key: 128) == nil)
        #expect(Shortcut(key: Int64(kVK_Escape)) == nil)
        for code in Int64(0)...127 where code != kVK_Escape {
            let shortcut = try #require(Shortcut(key: code))
            #expect(shortcut.key == code)
            #expect(!shortcut.title.isEmpty)
            #expect(!shortcut.keycap.isEmpty)
            let data = try JSONEncoder().encode(shortcut)
            #expect(try JSONDecoder().decode(Shortcut.self, from: data) == shortcut)
        }
    }

    @Test func preservesOriginalStringAssignments() throws {
        for (name, shortcut) in [("fn", Shortcut.fn), ("rightOption", .rightOption)] {
            let data = try JSONEncoder().encode(name)
            #expect(try JSONDecoder().decode(Shortcut.self, from: data) == shortcut)
            #expect(try JSONEncoder().encode(shortcut) == data)
        }
    }

    @Test func invalidAssignmentDoesNotDiscardOtherSettings() throws {
        struct Settings: Decodable {
            let shortcut: Shortcut
            let language: String
        }
        for invalid in ["-1", "128", "1.5", "\(kVK_Escape)", #""unknown""#, "{}", "false"] {
            let data = Data(#"{"shortcut":\#(invalid),"language":"uk"}"#.utf8)
            let settings = try JSONDecoder().decode(Settings.self, from: data)
            #expect(settings.shortcut == .fn)
            #expect(settings.language == "uk")
        }
    }

    @Test func momentaryModifiersAndCapsLock() throws {
        #expect(Set(Shortcut.modifierKeys).count == 9)
        #expect(Shortcut.modifierKeys.contains(.fn))
        #expect(Shortcut.modifierKeys.contains(.rightOption))
        #expect(Shortcut.fn.keycap == "fn")
        #expect(Shortcut.fn.flag == .maskSecondaryFn)
        let caps = try #require(Shortcut(key: Int64(kVK_CapsLock)))
        #expect(caps.isCapsLock && caps.isModifier)
        #expect(caps.flag == .maskAlphaShift)
        #expect(!Shortcut.modifierKeys.contains(caps))
        for shortcut in Shortcut.modifierKeys {
            #expect(shortcut.isModifier)
            #expect(!shortcut.isCapsLock)
            #expect(shortcut.isPressed(in: shortcut.flag))
            #expect(!shortcut.isPressed(in: []))
        }
    }

    @Test func modifierTracksItsOwnSideWhenBothAreHeld() throws {
        let pairs = [
            (kVK_Control, kVK_RightControl, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK, CGEventFlags.maskControl),
            (kVK_Option, kVK_RightOption, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK, .maskAlternate),
            (kVK_Command, kVK_RightCommand, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK, .maskCommand),
            (kVK_Shift, kVK_RightShift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK, .maskShift)
        ]
        for (leftCode, rightCode, leftBit, rightBit, mask) in pairs {
            let left = try #require(Shortcut(key: Int64(leftCode)))
            let right = try #require(Shortcut(key: Int64(rightCode)))
            let l = CGEventFlags(rawValue: UInt64(leftBit))
            let r = CGEventFlags(rawValue: UInt64(rightBit))
            #expect(left.isPressed(in: [mask, l, r]))
            #expect(right.isPressed(in: [mask, l, r]))
            #expect(!left.isPressed(in: [mask, r]))
            #expect(!right.isPressed(in: [mask, l]))
            #expect(left.title.hasPrefix("Left "))
            #expect(right.title.hasPrefix("Right "))
            #expect(left.keycap.hasSuffix("L"))
            #expect(right.keycap.hasSuffix("R"))
        }
    }

    @Test func physicalKeysHaveDistinctLabelsAndNoModifierState() throws {
        let labels = [
            kVK_ANSI_A: "A", kVK_ANSI_Z: "Z", kVK_ANSI_1: "1", kVK_ANSI_Keypad1: "Num 1",
            kVK_ANSI_Quote: "'", kVK_ANSI_Backslash: "\\", kVK_Space: "Space", kVK_Return: "↩",
            kVK_LeftArrow: "←", kVK_PageDown: "⇟", kVK_F1: "F1", kVK_F12: "F12", kVK_F20: "F20"
        ]
        for (code, keycap) in labels {
            let shortcut = try #require(Shortcut(key: Int64(code)))
            #expect(shortcut.keycap == keycap)
            #expect(!shortcut.isModifier)
            #expect(shortcut.flag.isEmpty)
            #expect(!shortcut.isPressed(in: [.maskCommand, .maskSecondaryFn]))
        }
    }
}
