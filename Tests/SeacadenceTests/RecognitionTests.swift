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
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Один"}]},{"type":"eou"}]"#.utf8))
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"два"},{"text":"!","join":true}]}]"#.utf8))
        #expect(transcript.final == "Один два!")
        try transcript.consume(Data(#"[{"type":"replace","words":[{"text":"Один."},{"text":"\n\n","join":true},{"text":"Два."}]}]"#.utf8))
        #expect(transcript.final == "Один.\n\nДва.")
        #expect(throws: RecognitionError.invalidEvents) {
            try transcript.consume(Data(#"[{"type":"commit"}]"#.utf8))
        }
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
