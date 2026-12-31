import AVFAudio
import Foundation
import Testing
@testable import Seacadence

struct RecognitionTests {
    @Test func eventsNeverCommitDraftsOrDuplicateParagraphs() throws {
        var transcript = Transcript()
        try transcript.consume(Data(#"[{"type":"partial","open":[{"text":"Черновик"}],"tail":[]}]"#.utf8))
        #expect(transcript.hasSpeech)
        #expect(transcript.final.isEmpty)
        #expect(transcript.recentWords.isEmpty)
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Один"}]},{"type":"eou"}]"#.utf8))
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"два"},{"text":"!","join":true}]}]"#.utf8))
        #expect(transcript.final == "Один два!")
        try transcript.consume(Data(#"[{"type":"replace","words":[{"text":"Один."},{"text":"\n\n","join":true},{"text":"Два."}]}]"#.utf8))
        #expect(transcript.final == "Один.\n\nДва.")
        #expect(transcript.recentWords.isEmpty)
        #expect(throws: RecognitionError.invalidEvents) {
            try transcript.consume(Data(#"[{"type":"commit"}]"#.utf8))
        }
    }

    @Test func previewReplacesTheDraftAndRestoresCommittedWordsWhenItShrinks() throws {
        var transcript = Transcript(previewWordLimit: 3)
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Вот"},{"text":"мой"},{"text":"первый"},{"text":"проект."}]}]"#.utf8))
        #expect(transcript.recentWords == "мой первый проект.")
        try transcript.consume(Data(#"[{"type":"partial","open":[{"text":"Запусти"}],"tail":[{"text":"Git"},{"text":"ак"}]}]"#.utf8))
        #expect(transcript.recentWords == "Запусти Git ак")
        try transcript.consume(Data(#"[{"type":"partial","open":[{"text":"Открой"}],"tail":[{"text":"GitH"}]}]"#.utf8))
        #expect(transcript.recentWords == "проект. Открой GitH")
        try transcript.consume(Data(#"[{"type":"eou","p":0.2}]"#.utf8))
        #expect(transcript.hasSpeechBoundary)
        #expect(transcript.recentWords == "проект. Открой GitH")
        #expect(transcript.final == "Вот мой первый проект.")
        try transcript.consume(Data(#"[{"type":"partial","open":[],"tail":[]}]"#.utf8))
        #expect(transcript.recentWords == "мой первый проект.")
    }

    @Test func previewJoinsFragmentsAndPunctuationWithoutConsumingWordSlots() throws {
        var transcript = Transcript(previewWordLimit: 2)
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Открой"},{"text":"Git"}]}]"#.utf8))
        try transcript.consume(Data(#"[{"type":"partial","open":[{"text":"Hu","join":true}],"tail":[{"text":"b","join":true},{"text":"!","join":true}]}]"#.utf8))
        #expect(transcript.recentWords == "Открой GitHub!")
        #expect(transcript.final == "Открой Git")
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Hub","join":true},{"text":".","join":true}]},{"type":"eou"}]"#.utf8))
        #expect(transcript.recentWords == "Открой GitHub.")
        #expect(transcript.final == "Открой GitHub.")
        try transcript.consume(Data(#"[{"type":"partial","open":[],"tail":[{"text":"Дал"}]}]"#.utf8))
        #expect(transcript.recentWords == "GitHub. Дал")
    }

    @Test func previewFlattensParagraphsOnlyForDisplayAndKeepsLimitAfterReset() throws {
        var transcript = Transcript(previewWordLimit: 4)
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Раньше"}]},{"type":"partial","tail":[{"text":"черновик"}]}]"#.utf8))
        #expect(transcript.recentWords == "Раньше черновик")
        try transcript.consume(Data(#"[{"type":"replace","words":[{"text":"Привіт."},{"text":"\n\n","join":true},{"text":"Добрий","join":true},{"text":"день!"}]}]"#.utf8))
        #expect(transcript.recentWords == "Привіт. Добрий день!")
        #expect(transcript.final == "Привіт.\n\nДобрий день!")
        transcript.reset()
        #expect(transcript.recentWords.isEmpty)
        #expect(transcript.final.isEmpty)
        #expect(!transcript.hasSpeech)
        try transcript.consume(Data(#"[{"type":"partial","tail":[{"text":"One two"},{"text":"three"},{"text":"four"},{"text":"fi"}]}]"#.utf8))
        #expect(transcript.recentWords == "two three four fi")
        #expect(transcript.final.isEmpty)
    }

    @Test func silenceStaysSilentInAllBuiltInLanguages() throws {
        let models = try SpeechModels()
        for language in [.auto] + Language.builtIn {
            let session = try SpeechSession(models: models, language: language, hints: ["Seacadence"])
            for _ in 0..<50 { try session.push(Array(repeating: 0, count: 640)) }
            let text = try session.finish()
            #expect(text.isEmpty)
            #expect(!session.transcript.hasSpeech)
            if language == .auto { #expect(session.selectedLanguage == nil) }
        }
    }

    @Test func autoIgnoresSilenceAndNoiseWithoutASpeechBoundary() throws {
        let models = try SpeechModels()
        var seed: UInt32 = 12_345
        let noise: [Float] = (0..<64_000).map { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return (Float(seed) / Float(UInt32.max) - 0.5) * 0.02
        }
        for audio in [[Float](repeating: 0, count: 3_200), Array(noise.prefix(3_200)), noise] {
            let session = try SpeechSession(models: models, language: .auto, hints: ["Seacadence"])
            try session.push(audio)
            #expect(try session.finish().isEmpty)
            #expect(!session.transcript.hasSpeech)
            #expect(session.selectedLanguage == nil)
        }
    }

    // SEACADENCE_SHORT_FIXTURE: an English "Yes" (Samantha, 186 wpm), mono 16 kHz.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_SHORT_FIXTURE"] != nil))
    func autoKeepsAWordBelowTinyLIDsMinimumDuration() throws {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_SHORT_FIXTURE"])
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        try #require(file.processingFormat.sampleRate == 16_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 3_200))
        try file.read(into: buffer)
        try #require(buffer.frameLength == 3_200)
        let channel = try #require(buffer.floatChannelData?[0])
        let word = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let models = try SpeechModels()
        for trailingSilence in [0, 32_000] {
            let session = try SpeechSession(models: models, language: .auto, hints: [], preferredLanguage: .en)
            try session.push(word)
            try session.push(Array(repeating: 0, count: trailingSilence))
            let result = try session.finish()
            #expect(session.selectedLanguage == .en)
            #expect(result.lowercased().trimmingCharacters(in: .punctuationCharacters) == "yes")
        }
    }

    @Test func missingModelsFailCleanly() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(throws: RecognitionError.unavailableModels) { try SpeechModels(directory: directory) }
    }

    @Test func storesOnlyPreferences() throws {
        let name = "SeacadenceTests.\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        #expect(Preferences.load(from: store) == Preferences())
        let preferences = Preferences(language: .uk, mode: .raw, shortcut: .rightOption,
                                      entries: [DictionaryEntry(spoken: "Сирум", written: "Searoom")])
        preferences.save(to: store)
        #expect(Preferences.load(from: store) == preferences)
        #expect(store.persistentDomain(forName: name)?.count == 1)
    }
}
