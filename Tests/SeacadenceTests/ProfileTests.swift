import Foundation
import Testing
@testable import Seacadence

struct ProfileTests {
    @Test func readsOriginalSettings() throws {
        let json = #"{"language":"uk","mode":"raw","shortcut":"rightOption","entries":[{"id":"D709C3D0-905B-4EAF-B775-69AF7030576E","spoken":"сирум","written":"Searoom"}]}"#
        let settings = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        #expect(settings.preferredLanguage == .uk)
        #expect(settings.entries.first?.written == "Searoom")
        #expect(settings.shortcut == .rightOption)
        #expect(settings.mode == .raw)
        #expect(settings.recordingOverlay == .waveform)
        #expect(settings.insertionMethod == .automatic)
        #expect(settings.insertionTiming == .onRelease)
        #expect(settings.profiles.isEmpty)
    }

    @Test func unknownTimingKeepsOtherSettingsAndWaitsForCompletion() throws {
        let json = #"{"language":"uk","insertionTiming":"Unknown","insertionMethod":"Direct"}"#
        let settings = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        #expect(settings.language == .uk)
        #expect(settings.insertionMethod == .direct)
        #expect(settings.insertionTiming == .onRelease)
    }

    @Test(arguments: InsertionTiming.allCases)
    func timingIsIndependentOfTheOverlayAndAppMethod(_ timing: InsertionTiming) throws {
        let profile = ApplicationProfile(id: "test.editor", name: "Editor", insertionMethod: .direct)
        let settings = Preferences(profiles: [profile], insertionMethod: .paste, insertionTiming: timing,
                                   recordingOverlay: .hidden)
        let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(settings))
        #expect(restored == settings)
        let editor = restored.resolved(for: profile.id)
        #expect(editor.insertionMethod == .direct)
        #expect(editor.insertionTiming == timing)
        #expect(editor.recordingOverlay == .hidden)
        #expect(restored.resolved(for: nil).insertionTiming == timing)
    }

    @Test(arguments: RecordingOverlay.allCases)
    func recordingOverlayIsSavedForAllApps(_ mode: RecordingOverlay) throws {
        let profile = ApplicationProfile(id: "test.editor", name: "Editor", mode: .raw)
        let settings = Preferences(profiles: [profile], recordingOverlay: mode)
        let restored = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(settings))
        #expect(restored.recordingOverlay == mode)
        #expect(restored.resolved(for: profile.id).recordingOverlay == mode)
    }

    @Test func olderProfilesInheritTheCurrentInsertionMethod() throws {
        let json = #"{"profiles":[{"id":"test.editor","name":"Editor","entries":[],"snippets":[]}]}"#
        var settings = try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
        #expect(settings.profiles.first?.insertionMethod == nil)
        settings.insertionMethod = .typing
        #expect(settings.resolved(for: "test.editor").insertionMethod == .typing)
    }

    @Test(arguments: InsertionMethod.allCases)
    func insertionOverrideOnlyAppliesToItsApp(_ method: InsertionMethod) throws {
        var settings = Preferences()
        let global: InsertionMethod = method == .paste ? .direct : .paste
        settings.insertionMethod = global
        settings.profiles = [.init(id: "test.editor", name: "Editor", insertionMethod: method)]
        let saved = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(settings))
        #expect(saved.resolved(for: "test.editor").insertionMethod == method)
        #expect(saved.resolved(for: "other").insertionMethod == global)
        #expect(saved.resolved(for: nil).insertionMethod == global)
    }

    @Test func onlySpecificProfileOverridesGlobalDefaults() throws {
        var settings = Preferences()
        settings.entries = [.init(spoken: "тест", written: "A")]
        settings.profiles = [.init(id: "test.bundle", name: "Test", entries: [.init(spoken: "тест", written: "B")], style: .chat)]
        let selected = settings.resolved(for: "test.bundle")
        #expect(selected.formatted("Тест.", language: .ru).text == "B")
        #expect(settings.resolved(for: "other").formatted("Тест.", language: .ru).text == "A.")
        #expect(settings.resolved(for: nil).hints == ["A"])
        #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test func shortcutNeedsAnEntirePhraseAndPreservesBody() {
        var settings = Preferences()
        settings.snippets = [.init(phrase: "подпись", replacement: "Hello,\n  This is my signature.")]
        #expect(settings.formatted("Подпись!", language: .ru).text == "Hello,\n  This is my signature.")
        #expect(!settings.formatted("Моя подпись.", language: .ru).expanded)
        #expect(settings.hints == ["подпись"])
        settings.mode = .raw
        #expect(settings.formatted("Подпись.", language: .ru).text == "Подпись.")
    }

    @Test func perAppSmartPreferencesRoundTrip() throws {
        var settings = Preferences()
        settings.profiles = [.init(id: "example.mail", name: "Mail", mode: .smart, style: .trailingSpace, smartLayout: .email)]
        settings.voiceEditsEnabled = true
        let saved = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(settings))
        #expect(saved == settings)
        let mail = saved.resolved(for: "example.mail")
        #expect(mail.mode == .smart)
        #expect(mail.smartLayout == .email)
        #expect(mail.formatted("Hello.", language: .en).text == "Hello.")
        #expect(saved.resolved(for: "other").smartLayout == .automatic)
        #expect(saved.resolved(for: "other").mode == .clean)
    }
}
