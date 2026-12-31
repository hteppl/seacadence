import CTinyASR
import Foundation

enum RecognitionError: Error {
    case incompatibleLibrary, unavailableModels, sessionFailed, invalidEvents
}

/// Native objects stay on the recognition queue. Sessions retain the exact
/// model they borrow, even if a different language pack replaces the cache.
private final class Recognizer {
    let pointer: OpaquePointer

    init(asr: URL, directory: URL) throws {
        let vad = directory.appendingPathComponent("silero_vad.onnx").path
        let para = directory.appendingPathComponent("tinypar.tpar").path
        guard let models = tinyasr_load_file(asr.path, vad, nil, 0) else {
            throw RecognitionError.unavailableModels
        }
        guard tinyasr_set_para_file(models, para, nil, 0) == 1 else {
            tinyasr_free(models)
            throw RecognitionError.unavailableModels
        }
        tinyasr_set_threads(models, 4)
        pointer = models
    }

    deinit { tinyasr_free(pointer) }
}

final class SpeechModels {
    private let directory: URL
    private let packs: LanguagePacks
    private let base: Recognizer
    private var extra: (pack: LanguagePack, model: Recognizer)?
    private var lid: OpaquePointer?

    static var directory: URL {
        if Bundle.main.bundleURL.pathExtension == "app", let resources = Bundle.main.resourceURL {
            return resources.appendingPathComponent("Models")
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".local/models")
    }

    init(directory: URL = SpeechModels.directory, packs: LanguagePacks = .shared) throws {
        guard tinyasr_version() == 10 else { throw RecognitionError.incompatibleLibrary }
        self.directory = directory
        self.packs = packs
        base = try Recognizer(asr: directory.appendingPathComponent("en-ru-uk.tzf"), directory: directory)
    }

    deinit { if let lid { tinylid_free(lid) } }

    fileprivate func isAvailable(_ language: Language) -> Bool {
        guard let pack = language.pack else { return language != .auto }
        return FileManager.default.fileExists(atPath: packs.file(pack).path)
    }

    fileprivate func recognizer(for language: Language) throws -> Recognizer {
        guard isAvailable(language) else { throw RecognitionError.unavailableModels }
        guard let pack = language.pack else { return base }
        if let extra, extra.pack == pack { return extra.model }
        guard packs.verified(pack) else { throw RecognitionError.unavailableModels }
        let model = try Recognizer(asr: packs.file(pack), directory: directory)
        extra = (pack, model)
        return model
    }

    // Lazy loading keeps manual dictation available even if TinyLID is missing.
    fileprivate func detector() throws -> OpaquePointer {
        if let lid { return lid }
        let weights = try Data(contentsOf: directory.appendingPathComponent("tinylid.bin"))
        let vad = try Data(contentsOf: directory.appendingPathComponent("silero_vad.onnx"))
        let model = weights.withUnsafeBytes { tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        guard let model else { throw RecognitionError.unavailableModels }
        let status = vad.withUnsafeBytes {
            tinylid_set_vad(model, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        guard status == 0 else {
            tinylid_free(model)
            throw RecognitionError.unavailableModels
        }
        tinylid_set_threads(model, 4)
        lid = model
        return model
    }
}

struct Transcript {
    private struct Word: Decodable {
        let text: String
        let join: Bool?
    }

    private struct Event: Decodable {
        enum Kind: String, Decodable { case commit, partial, eou, replace }
        let type: Kind
        let words: [Word]?
        let open: [Word]?
        let tail: [Word]?
    }

    // Keep only the committed suffix. A new partial can shrink or vanish, in
    // which case earlier committed words should come back into view.
    private struct Preview {
        let limit: Int
        var words: [String] = []
        var canJoin = false

        mutating func append(_ input: [Word]) {
            for word in input where !word.text.isEmpty {
                var join = canJoin && word.join == true && word.text.first?.isWhitespace == false
                for part in word.text.split(whereSeparator: \.isWhitespace) {
                    if join {
                        words[words.count - 1].append(contentsOf: part)
                        join = false
                    } else {
                        if words.count == limit { words.removeFirst() }
                        words.append(String(part))
                    }
                }
                // TinyPar inserts a newline and marks the following word as joined.
                canJoin = word.text.last?.isWhitespace == false
            }
        }
    }

    private var committed: Preview
    private(set) var recentWords = ""
    private(set) var final = ""
    private(set) var hasSpeech = false
    private(set) var hasSpeechBoundary = false

    init(previewWordLimit: Int = 0) {
        committed = Preview(limit: max(0, previewWordLimit))
    }

    mutating func reset() {
        self = Transcript(previewWordLimit: committed.limit)
    }

    mutating func consume(_ json: Data) throws {
        let events = try JSONDecoder().decode([Event].self, from: json)
        for event in events {
            switch event.type {
            case .partial:
                if event.open?.isEmpty == false || event.tail?.isEmpty == false { hasSpeech = true }
                // TinyASR replaces the whole draft: full-context words, then the live tail.
                if committed.limit > 0 {
                    var draft = committed
                    draft.append(event.open ?? [])
                    draft.append(event.tail ?? [])
                    recentWords = draft.words.joined(separator: " ")
                }
            case .commit, .replace:
                guard let words = event.words else { throw RecognitionError.invalidEvents }
                if event.type == .replace { final = "" }
                for word in words where !word.text.isEmpty {
                    if word.join != true, let previous = final.last, !previous.isWhitespace { final += " " }
                    final += word.text
                    hasSpeech = true
                }
                if committed.limit > 0 {
                    if event.type == .replace { committed = Preview(limit: committed.limit) }
                    committed.append(words)
                    recentWords = committed.words.joined(separator: " ")
                }
            case .eou:
                hasSpeechBoundary = true // A pause does not finish a push-to-talk session.
            }
        }
    }
}

final class SpeechSession {
    private let models: SpeechModels
    private let hints: [String]
    private let weight: Float
    private let candidates: [Language]
    private let preferred: Language
    private var recognizer: Recognizer?
    private var pointer: OpaquePointer?
    private var prefix = [Float]()
    private var nextProbe = 24_000 // 1.5 s of mono 16 kHz PCM.
    private(set) var selectedLanguage: Language?
    private(set) var transcript: Transcript

    init(models: SpeechModels, language: Language, hints: [String], weight: Float = 1.5,
         preferredLanguage: Language = .ru, autoLanguages: [Language] = Language.builtIn,
         previewWordLimit: Int = 0) throws {
        self.models = models
        self.hints = hints
        self.weight = weight
        transcript = Transcript(previewWordLimit: previewWordLimit)
        let choices = language == .auto ? Language.allCases.filter {
            autoLanguages.contains($0) && models.isAvailable($0)
        } : [language]
        guard let first = choices.first else { throw RecognitionError.unavailableModels }
        candidates = choices
        preferred = choices.contains(preferredLanguage) ? preferredLanguage : first
        if choices.count == 1 {
            try start(first)
        } else {
            _ = try models.detector()
        }
    }

    deinit { if let pointer { tinyasr_session_free(pointer) } }

    private func start(_ language: Language) throws {
        let model = try models.recognizer(for: language)
        guard let session = tinyasr_session_new(model.pointer, language.rawValue, {
            ProcessInfo.processInfo.systemUptime
        }, 4, 0, nil, 0) else { throw RecognitionError.sessionFailed }
        recognizer = model
        pointer = session
        selectedLanguage = language
        if !hints.isEmpty {
            tinyasr_session_set_context(session, hints.joined(separator: "\n"), nil, nil, weight)
        }
    }

    func push(_ audio: [Float]) throws {
        var remaining = audio[...]
        while pointer == nil, !remaining.isEmpty {
            let count = min(nextProbe - prefix.count, remaining.count)
            prefix += remaining.prefix(count)
            remaining = remaining.dropFirst(count)
            if prefix.count == nextProbe { try identify(finishing: false) }
        }
        guard let pointer, !remaining.isEmpty else { return }
        try remaining.withUnsafeBufferPointer {
            try consume(tinyasr_session_push(pointer, $0.baseAddress, $0.count))
        }
    }

    func finish() throws -> String {
        if pointer == nil, !prefix.isEmpty { try identify(finishing: true) }
        guard let pointer else { return "" }
        try consume(tinyasr_session_finish(pointer))
        return transcript.final
    }

    private func identify(finishing: Bool) throws {
        let lid = try models.detector()
        var speech = [Float](repeating: 0, count: prefix.count)
        let count = tinylid_speech(lid, prefix, prefix.count, &speech)
        guard count >= 0 else { throw RecognitionError.sessionFailed }
        guard count > 0 else {
            if try recoverShortSpeech(finishing: finishing) {
                prefix.removeAll()
                return
            }
            // Keep overlap for a word starting at the end of a silent window.
            if finishing { prefix.removeAll() }
            else {
                prefix.removeFirst(prefix.count - 12_000)
                nextProbe = 24_000
            }
            return
        }

        // Wait for 1.2 s of speech, or decide after 4 s even with long pauses.
        let short = count < 19_200
        let canWait = !finishing && prefix.count < 64_000
        if canWait && short {
            nextProbe = min(64_000, prefix.count + 8_000)
            return
        }

        var code = [CChar](repeating: 0, count: 32)
        var confidence: Float = 0
        let languages = candidates.map(\.rawValue).joined(separator: ",")
        let result = tinylid_detect(lid, prefix, prefix.count, languages, &code, 32, &confidence)
        let name = String(decoding: code.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        guard result == 1, let language = Language(rawValue: name), candidates.contains(language) else {
            throw RecognitionError.sessionFailed
        }
        // Similar-sounding openings can flip the result during the next half second.
        let uncertain = confidence < 0.7
        if canWait && uncertain && count < 28_800 {
            nextProbe = min(64_000, prefix.count + 8_000)
            return
        }
        try start(short && uncertain ? preferred : language)
        try consume(tinyasr_session_push(pointer, prefix, prefix.count))
        prefix.removeAll()
    }

    // TinyLID drops segments shorter than 250 ms. TinyASR's streaming VAD
    // still emits an end-of-utterance event after a brief word and a pause.
    // Check before finish(), which can also emit eou for an unvoiced guess.
    private func recoverShortSpeech(finishing: Bool) throws -> Bool {
        let retiring = finishing ? prefix[...] : prefix.dropLast(12_000)
        guard retiring.contains(where: { abs($0) > 0.001 }) else { return false }
        try start(preferred)
        try consume(tinyasr_session_push(pointer, prefix, prefix.count))
        if finishing && !transcript.hasSpeechBoundary {
            let pause = [Float](repeating: 0, count: 8_000) // Reach TinyASR's 480 ms pause check.
            try consume(tinyasr_session_push(pointer, pause, pause.count))
        }
        if transcript.hasSpeechBoundary { return true }
        tinyasr_session_free(pointer)
        pointer = nil
        recognizer = nil
        selectedLanguage = nil
        transcript.reset()
        return false
    }

    private func consume(_ json: UnsafePointer<CChar>?) throws {
        guard let json else { throw RecognitionError.invalidEvents }
        let length = strlen(json)
        if length == 2, json[0] == 91, json[1] == 93 { return } // []
        try transcript.consume(Data(bytes: json, count: length))
    }
}
