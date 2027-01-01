import AVFAudio
import Foundation
import Testing
@testable import Seacadence

struct LanguagePacksTests {
    private var temporaryDirectory: URL {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    }

    @Test func eachLanguageHasOneSource() {
        let all = Language.available(in: Set(LanguagePack.allCases))
        #expect(all == Language.allCases.filter { $0 != .auto })
        #expect(Language.available(in: []) == [.ru, .en, .uk])
        #expect(Language.en.pack == nil)
        #expect(Language.de.pack == .frDe)
        #expect(Language.pl.pack == .plCsSk)
    }

    @Test func removalKeepsValidChoicesAndRepairsFallback() {
        var settings = Preferences(language: .de, preferredLanguage: .fr, autoLanguages: [.fr, .auto, .en, .en])
        settings.reconcileLanguages(with: [.frDe])
        #expect(settings.language == .de)
        #expect(settings.preferredLanguage == .fr)
        #expect(settings.autoLanguages == [.en, .fr])
        settings.reconcileLanguages(with: [])
        #expect(settings.language == .en)
        #expect(settings.preferredLanguage == .en)
        #expect(settings.autoLanguages == [.en])

        settings.language = .auto
        settings.autoLanguages = [.pl]
        settings.reconcileLanguages(with: [])
        #expect(settings.language == .auto)
        #expect(settings.autoLanguages == Language.builtIn)
        #expect(settings.autoLanguages.contains(settings.preferredLanguage))
    }

    @Test func refusesInvalidArchiveWithoutOverwritingExistingFile() async throws {
        let directory = temporaryDirectory
        let store = LanguagePacks(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = directory.appending(path: "invalid.gz")
        try Data("invalid".utf8).write(to: archive)
        let previous = Data("previous".utf8)
        try previous.write(to: store.file(.frDe))
        await #expect(throws: LanguagePacks.Failure.integrity) {
            try await store.install(.frDe, archive: archive)
        }
        let stillPresent = try Data(contentsOf: store.file(.frDe))
        #expect(stillPresent == previous)
        #expect(await store.installed().isEmpty)
    }

    @Test func removalRefusesDirectoriesAndSymbolicLinks() async throws {
        let directory = temporaryDirectory
        let store = LanguagePacks(directory: directory)
        let folder = store.file(.frDe)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let otherFile = folder.appending(path: "preserve")
        try Data("untouched".utf8).write(to: otherFile)
        let link = store.file(.plCsSk)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: otherFile)
        for pack in [LanguagePack.frDe, .plCsSk] {
            #expect(!store.verified(pack))
            await #expect(throws: LanguagePacks.Failure.integrity) { try await store.remove(pack) }
        }
        #expect(try Data(contentsOf: otherFile) == Data("untouched".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == otherFile.path)
    }

    @Test func removalOnlyDeletesTheSelectedModel() async throws {
        let directory = temporaryDirectory
        let store = LanguagePacks(directory: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("one".utf8).write(to: store.file(.frDe))
        try Data("two".utf8).write(to: store.file(.esItPt))
        try await store.remove(.frDe)
        #expect(!FileManager.default.fileExists(atPath: store.file(.frDe).path))
        #expect(try Data(contentsOf: store.file(.esItPt)) == Data("two".utf8))
    }

    @Test func noImplicitDownloadAndNoInactiveCandidates() throws {
        let directory = temporaryDirectory
        let models = try SpeechModels(packs: LanguagePacks(directory: directory))
        #expect(throws: RecognitionError.unavailableModels) {
            try SpeechSession(models: models, language: .de, hints: [])
        }
        #expect(throws: RecognitionError.unavailableModels) {
            try SpeechSession(models: models, language: .auto, hints: [], autoLanguages: [.auto, .de])
        }
        let session = try SpeechSession(models: models, language: .auto, hints: [],
                                        preferredLanguage: .ru, autoLanguages: [.de, .uk, .uk])
        #expect(session.selectedLanguage == .uk)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    // Explicit opt-in only. Ordinary unit tests never contact a model host.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_DOWNLOAD_TESTS"] == "1"))
    func downloadRecognizeAndRemove() async throws {
        let directory = temporaryDirectory
        let store = LanguagePacks(directory: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let models = try SpeechModels(packs: store)
        for pack in LanguagePack.allCases {
            try await store.download(pack)
            #expect(await store.installed() == [pack])
            for language in pack.languages {
                let session = try SpeechSession(models: models, language: language, hints: [])
                try session.push(Array(repeating: 0, count: 32_000))
                #expect(try session.finish().isEmpty)
            }
            try await store.remove(pack)
            #expect(await store.installed().isEmpty)
            #expect(throws: RecognitionError.unavailableModels) {
                try SpeechSession(models: models, language: pack.languages[0], hints: [])
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["SEACADENCE_AUTO_FIXTURES"] != nil))
    func autoReplaysTheWholeUtteranceExactlyOnce() throws {
        let root = try #require(ProcessInfo.processInfo.environment["SEACADENCE_AUTO_FIXTURES"])
        let models = try SpeechModels()
        for language in Language.builtIn {
            let url = URL(fileURLWithPath: root).appending(path: "\(language.rawValue).wav")
            let file = try AVAudioFile(forReading: url)
            try #require(file.processingFormat.sampleRate == 16_000)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                      frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let pcm = try #require(buffer.floatChannelData?[0])
            let audio = Array(UnsafeBufferPointer(start: pcm, count: Int(buffer.frameLength)))
            let manual = try SpeechSession(models: models, language: language, hints: [])
            try manual.push(audio)
            let expected = try manual.finish()
            try #require(!expected.isEmpty)
            let auto = try SpeechSession(models: models, language: .auto, hints: [])
            for index in stride(from: 0, to: audio.count, by: 640) {
                try auto.push(Array(audio[index..<min(index + 640, audio.count)]))
            }
            #expect(auto.selectedLanguage == language)
            let actual = try auto.finish()
            #expect(actual == expected)

            if language == .en {
                let delayed = try SpeechSession(models: models, language: .auto, hints: [])
                try delayed.push(Array(repeating: 0, count: 96_000))
                #expect(delayed.selectedLanguage == nil)
                try delayed.push(audio)
                #expect(delayed.selectedLanguage == .en)
                #expect(try !delayed.finish().isEmpty)

                let short = try SpeechSession(models: models, language: .auto, hints: [], preferredLanguage: .uk)
                try short.push(Array(audio.prefix(9_600)))
                #expect(short.selectedLanguage == nil)
                _ = try short.finish()
                #expect(short.selectedLanguage == .uk)
            }
        }
    }
}
