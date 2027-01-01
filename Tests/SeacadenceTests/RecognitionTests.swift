import AVFAudio
import Foundation
import Testing
@testable import Seacadence

struct RecognitionTests {
    @Test func onlyRecognizersParagraphBreaksHaveASingleLineAlternative() throws {
        var transcript = Transcript(liveInput: true)
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Первая."},{"text":"Вторая."}]}]"#.utf8))
        try transcript.consume(Data(#"[{"type":"replace","words":[{"text":"Первая."},{"text":"\n\n","join":true},{"text":"Вторая.","join":true}]}]"#.utf8))
        #expect(transcript.final == "Первая.\n\nВторая.")
        #expect(transcript.beforeParagraphs == "Первая. Вторая.")
        try transcript.consume(Data(#"[{"type":"replace","words":[{"text":"Не та же фраза.\nВторая."}]}]"#.utf8))
        #expect(transcript.beforeParagraphs == nil)
    }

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
        #expect(transcript.liveText.isEmpty)
        #expect(transcript.liveRevision == 0)
        #expect(throws: RecognitionError.invalidEvents) {
            try transcript.consume(Data(#"[{"type":"commit"}]"#.utf8))
        }
    }

    @Test func liveInputTracksRevisionsWithoutAnOverlay() throws {
        var transcript = Transcript(liveInput: true)
        try transcript.consume(Data(#"[{"type":"partial","open":[{"text":"Проверь"}],"tail":[{"text":"старый"},{"text":"проект"}]}]"#.utf8))
        #expect(transcript.liveText == "Проверь старый проект")
        #expect(transcript.liveRevision == 1)
        #expect(transcript.recentWords.isEmpty)
        #expect(transcript.final.isEmpty)

        try transcript.consume(Data(#"[{"type":"partial","open":[{"text":"Проверь"},{"text":"новый"}],"tail":[{"text":"проект."}]},{"type":"eou"}]"#.utf8))
        #expect(transcript.liveText == "Проверь новый проект.")
        #expect(transcript.liveRevision == 2)
        try transcript.consume(Data(#"[{"type":"eou"}]"#.utf8))
        try transcript.consume(Data(#"[]"#.utf8))
        #expect(transcript.liveText == "Проверь новый проект.")
        #expect(transcript.liveRevision == 2)

        // Moving the same words from tail to open to final must not trigger a rewrite.
        try transcript.consume(Data(#"[{"type":"partial","open":[{"text":"Проверь новый проект."}],"tail":[]}]"#.utf8))
        #expect(transcript.liveRevision == 2)
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Проверь"}]},{"type":"partial","tail":[{"text":"новый проект."}]}]"#.utf8))
        #expect(transcript.final == "Проверь")
        #expect(transcript.liveText == "Проверь новый проект.")
        #expect(transcript.liveRevision == 2)
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"новый проект."}]}]"#.utf8))
        #expect(transcript.liveText == transcript.final)
        #expect(transcript.liveRevision == 2)
    }

    @Test func speculativeWordOnlyAffectsTheDraftUntilTheFirstStreamingResult() throws {
        var transcript = Transcript(previewWordLimit: 3, liveInput: true)
        transcript.previewFirstWord("Проверь")
        try transcript.consume(Data(#"[{"type":"partial","open":[],"tail":[]},{"type":"eou"}]"#.utf8))
        #expect(transcript.liveText == "Проверь")
        #expect(transcript.liveRevision == 1)
        #expect(!transcript.hasSpeech)
        #expect(transcript.recentWords.isEmpty)
        #expect(transcript.final.isEmpty)

        try transcript.consume(Data(#"[{"type":"partial","open":[{"text":"Проверим"}]}]"#.utf8))
        transcript.previewFirstWord("Проверь")
        #expect(transcript.liveText == "Проверим")
        #expect(transcript.liveRevision == 2)
        #expect(transcript.recentWords == "Проверим")
        try transcript.consume(Data(#"[{"type":"partial","open":[],"tail":[]}]"#.utf8))
        #expect(transcript.liveText.isEmpty)
        #expect(transcript.liveRevision == 3)
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Проверим."}]}]"#.utf8))
        #expect(transcript.final == "Проверим.")
        #expect(transcript.liveText == transcript.final)

        var ordinary = Transcript()
        ordinary.previewFirstWord("Проверь")
        #expect(ordinary.liveRevision == 0)
        #expect(ordinary.liveText.isEmpty)
    }

    @Test func liveInputPreservesJoinedWordsRepetitionsAndParagraphs() throws {
        var transcript = Transcript(previewWordLimit: 2, liveInput: true)
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Открой Git"}]},{"type":"partial","open":[{"text":"Hu","join":true}],"tail":[{"text":"b","join":true},{"text":".","join":true}]}]"#.utf8))
        #expect(transcript.liveText == "Открой GitHub.")
        #expect(transcript.final == "Открой Git")
        try transcript.consume(Data(#"[{"type":"commit","words":[{"text":"Hub!","join":true},{"text":"Да,"}]},{"type":"partial","tail":[{"text":"да,"},{"text":"продолжай."}]}]"#.utf8))
        #expect(transcript.liveText == "Открой GitHub! Да, да, продолжай.")
        #expect(transcript.recentWords == "да, продолжай.")
        #expect(transcript.liveRevision == 2)

        try transcript.consume(Data(#"[{"type":"partial","open":[],"tail":[]}]"#.utf8))
        #expect(transcript.liveText == "Открой GitHub! Да,")
        #expect(transcript.liveRevision == 3)
        try transcript.consume(Data(#"[{"type":"partial","tail":[{"text":"позже"}]},{"type":"replace","words":[{"text":"Открой GitHub!"},{"text":"\n\n","join":true},{"text":"Да.","join":true}]}]"#.utf8))
        #expect(transcript.liveText == "Открой GitHub!\n\nДа.")
        #expect(transcript.liveText == transcript.final)
        #expect(transcript.liveRevision == 4)
        #expect(transcript.recentWords == "GitHub! Да.")

        transcript.reset()
        #expect(transcript.liveText.isEmpty)
        #expect(transcript.liveRevision == 0)
        try transcript.consume(Data(#"[{"type":"partial","tail":[{"text":"Новая фраза здесь"}]}]"#.utf8))
        #expect(transcript.liveText == "Новая фраза здесь")
        #expect(transcript.recentWords == "фраза здесь")
        #expect(transcript.liveRevision == 1)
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

    @Test func liveInputStaysEmptyThroughSilenceAndNoise() throws {
        let session = try SpeechSession(models: SpeechModels(), language: .ru, hints: [], liveInput: true)
        try session.push(Array(repeating: 0, count: 32_000))
        var seed: UInt32 = 12_345
        for _ in 0..<50 {
            let noise: [Float] = (0..<640).map { _ in
                seed = seed &* 1_664_525 &+ 1_013_904_223
                return (Float(seed) / Float(UInt32.max) - 0.5) * 0.04
            }
            try session.push(noise)
            #expect(session.transcript.liveRevision == 0)
        }
        #expect(try session.finish().isEmpty)
        #expect(session.transcript.liveText.isEmpty)
        #expect(!session.transcript.hasSpeech)
    }

    private func russianSample() throws -> [Float] {
        let path = try #require(ProcessInfo.processInfo.environment["SEACADENCE_AUTO_FIXTURES"])
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path).appendingPathComponent("ru.wav"))
        try #require(file.processingFormat.sampleRate == 16_000)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                   frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try #require(buffer.floatChannelData?[0])
        let audio = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        try #require(audio.count > 16_000)
        return audio
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_AUTO_FIXTURES"] != nil))
    func earlyRussianWordAppearsBeforeTheStreamAndDoesNotChangeTheFinal() throws {
        let audio = try russianSample()
        let models = try SpeechModels()
        let live = try SpeechSession(models: models, language: .ru, hints: [], liveInput: true)
        let regular = try SpeechSession(models: models, language: .ru, hints: [], liveInput: true,
                                        previewFirstWord: false)
        for session in [live, regular] {
            try session.push(Array(audio.prefix(8_959)))
            #expect(session.transcript.liveText.isEmpty)
            try session.push([audio[8_959]])
        }
        #expect(live.transcript.liveText == "Привет")
        #expect(live.transcript.liveRevision == 1)
        #expect(live.transcript.final.isEmpty)
        #expect(!live.transcript.hasSpeech)
        #expect(regular.transcript.liveText.isEmpty)

        for session in [live, regular] {
            try session.push(Array(audio[8_960..<16_000]))
            #expect(session.transcript.liveText.hasPrefix("Привет, я буду"))
            try session.push(Array(audio.dropFirst(16_000)))
        }
        let expected = try regular.finish()
        #expect(!expected.isEmpty)
        #expect(try live.finish() == expected)
        #expect(live.transcript.liveText == expected)

        let delayed = try SpeechSession(models: models, language: .ru, hints: [], liveInput: true)
        try delayed.push(Array(repeating: 0, count: 32_000))
        #expect(delayed.transcript.liveRevision == 0)
        try delayed.push(Array(audio.prefix(8_960)))
        #expect(delayed.transcript.liveText.hasPrefix("Привет"))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_AUTO_FIXTURES"] != nil))
    func longAutoStreamKeepsEachUtteranceAndItsLastWords() throws {
        let phrase = try russianSample() + [Float](repeating: 0, count: 16_000)
        let session = try SpeechSession(models: SpeechModels(), language: .auto, hints: [],
                                        previewWordLimit: 5, liveInput: true)
        // Cross multiple native commits, deliberately splitting 40 ms ASR frames.
        for _ in 0..<8 {
            for start in stride(from: 0, to: phrase.count, by: 473) {
                try session.push(Array(phrase[start..<min(start + 473, phrase.count)]))
            }
        }
        let text = try session.finish()
        #expect(session.selectedLanguage == .ru)
        #expect(text.lowercased().components(separatedBy: "привет").count - 1 == 8)
        #expect(text.lowercased().components(separatedBy: "кофе").count - 1 == 8)
        #expect(session.transcript.liveText == text)
        #expect(session.transcript.recentWords == text.split(whereSeparator: \.isWhitespace).suffix(5).joined(separator: " "))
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

    @Test func autoSkipsCorruptPacksBeforeDetectingTheLanguage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let packs = LanguagePacks(directory: directory)
        try Data("incomplete".utf8).write(to: packs.file(.frDe))
        let models = try SpeechModels(packs: packs)
        let session = try SpeechSession(models: models, language: .auto, hints: [],
                                        preferredLanguage: .fr, autoLanguages: [.fr, .de, .uk])
        #expect(session.selectedLanguage == .uk)
        #expect(throws: RecognitionError.unavailableModels) {
            try SpeechSession(models: models, language: .auto, hints: [], autoLanguages: [.fr, .de])
        }
        #expect(throws: RecognitionError.unavailableModels) {
            try SpeechSession(models: models, language: .fr, hints: [])
        }
    }

    @Test func missingDetectorDoesNotDisableManualRecognition() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for file in ["en-ru-uk.tzf", "silero_vad.onnx", "tinypar.tpar"] {
            try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent(file),
                withDestinationURL: SpeechModels.directory.appendingPathComponent(file))
        }
        let models = try SpeechModels(directory: directory)
        #expect(throws: RecognitionError.unavailableModels) {
            try SpeechSession(models: models, language: .auto, hints: [])
        }
        let manual = try SpeechSession(models: models, language: .ru, hints: [])
        #expect(manual.selectedLanguage == .ru)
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
