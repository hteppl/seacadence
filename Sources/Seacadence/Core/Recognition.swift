import CTinyASR
import Darwin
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
    // A replacement changes the inode. An in-place edit changes ctime even
    // when the size and modification date are preserved.
    private struct PackFile: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: time_t
        let nanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            device = info.st_dev
            inode = info.st_ino
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    private let directory: URL
    private let packs: LanguagePacks
    private let base: Recognizer
    private var checked: [LanguagePack: (file: PackFile, valid: Bool)] = [:]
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
        // Exclude corrupt packs before TinyLID chooses a language. Several
        // languages share each pack, so hash it just once per file revision.
        let url = packs.file(pack)
        let file = PackFile(url)
        if let file, let cached = checked[pack], cached.file == file { return cached.valid }
        if extra?.pack == pack { extra = nil }
        checked[pack] = nil
        guard let file else { return false }
        let valid = packs.verified(pack) && PackFile(url) == file
        checked[pack] = (file, valid)
        return valid
    }

    fileprivate func recognizer(for language: Language) throws -> Recognizer {
        guard isAvailable(language) else { throw RecognitionError.unavailableModels }
        guard let pack = language.pack else { return base }
        if let extra, extra.pack == pack { return extra.model }
        let model = try Recognizer(asr: packs.file(pack), directory: directory)
        extra = (pack, model)
        return model
    }

    // Lazy loading keeps manual dictation available even if TinyLID is missing.
    fileprivate func detector() throws -> OpaquePointer {
        if let lid { return lid }
        guard let weights = try? Data(contentsOf: directory.appendingPathComponent("tinylid.bin")),
              let vad = try? Data(contentsOf: directory.appendingPathComponent("silero_vad.onnx")) else {
            throw RecognitionError.unavailableModels
        }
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
    private let liveInput: Bool
    private(set) var liveText = ""
    private(set) var liveRevision = 0
    private(set) var recentWords = ""
    private(set) var final = ""
    private(set) var beforeParagraphs: String?
    private(set) var hasSpeech = false
    private(set) var hasSpeechBoundary = false

    init(previewWordLimit: Int = 0, liveInput: Bool = false) {
        self.liveInput = liveInput
        committed = Preview(limit: max(0, previewWordLimit))
    }

    mutating func reset() {
        self = Transcript(previewWordLimit: committed.limit, liveInput: liveInput)
    }

    // A speculative word must never count as speech or enter the final text.
    mutating func previewFirstWord(_ word: String) {
        guard liveInput, !hasSpeech else { return }
        updateLiveText(word)
    }

    private mutating func updateLiveText(_ next: String) {
        guard !next.utf8.elementsEqual(liveText.utf8) else { return }
        liveText = next
        liveRevision += 1
    }

    fileprivate static func firstWord(_ data: Data) -> String? {
        guard let words = try? JSONDecoder().decode([Word].self, from: data) else { return nil }
        var text = ""
        append(words, to: &text)
        guard let first = text.split(whereSeparator: \.isWhitespace).first else { return nil }
        let word = String(first).trimmingCharacters(in: .punctuationCharacters)
        return word.contains(where: { $0.isLetter || $0.isNumber }) ? word : nil
    }

    private static func append(_ words: [Word], to text: inout String) {
        for word in words where !word.text.isEmpty {
            if word.join != true, let previous = text.last, !previous.isWhitespace { text += " " }
            text += word.text
        }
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
                if event.type == .replace {
                    // TinyPar inserts paragraph separators at finish. Keep the
                    // committed single line only if that is the entire change.
                    let original = final
                    final = ""
                    Self.append(words, to: &final)
                    beforeParagraphs = liveInput && final.contains("\n") &&
                        final.split(separator: "\n").joined(separator: " ") == original ? original : nil
                } else {
                    Self.append(words, to: &final)
                    beforeParagraphs = nil
                }
                if !final.isEmpty { hasSpeech = true }
                if committed.limit > 0 {
                    if event.type == .replace { committed = Preview(limit: committed.limit) }
                    committed.append(words)
                    recentWords = committed.words.joined(separator: " ")
                }
            case .eou:
                hasSpeechBoundary = true // A pause does not finish a push-to-talk session.
            }
        }

        // A commit supersedes the prior draft. TinyASR supplies a fresh partial
        // for any remaining words. Compare only the visible result of the batch.
        guard liveInput, hasSpeech, let latest = events.last(where: { $0.type != .eou }) else { return }
        var next = final
        if latest.type == .partial {
            Self.append(latest.open ?? [], to: &next)
            Self.append(latest.tail ?? [], to: &next)
        }
        updateLiveText(next)
    }
}

// A leading pause helps TinyASR hear a word at the very start of a recording.
// Only the short, independent passes receive it. The streaming session
// keeps its original timing, context, punctuation and end-of-utterance decisions.
private struct FirstWordPreview {
    private static let silence = [Float](repeating: 0, count: 6_400)
    private var audio = [Float]()
    private var next = 320 // Check for a non-quiet 20 ms frame before counting speech.
    private var first: String?
    private(set) var finished = false

    mutating func push(_ samples: [Float], model: OpaquePointer, language: Language) -> String? {
        var input = samples[...]
        while !input.isEmpty {
            let count = min(next - audio.count, input.count)
            audio += input.prefix(count)
            input = input.dropFirst(count)
            guard audio.count == next else { break }
            if next == 320 {
                // Skip leading silence cheaply. The file decoder still applies Silero VAD.
                let energy = audio.reduce(Float(0)) { $0 + $1 * $1 }
                if energy < Float(audio.count) * 0.008 * 0.008 {
                    audio.removeAll(keepingCapacity: true)
                    continue
                }
                next = 7_040 // 440 ms, including the first partially voiced frame
            } else {
                let word = decode(model, language)
                if let word, first == word {
                    finished = true
                    return word
                }
                // Retry a slow or ambiguous onset once, but never show an
                // unconfirmed guess. Stop as soon as the real stream takes over.
                if next >= 10_880 || (next == 8_960 && word == nil) {
                    finished = true
                    break
                }
                first = word
                next += 1_920 // 560 ms, then at most 680 ms
            }
        }
        return nil
    }

    private func decode(_ model: OpaquePointer, _ language: Language) -> String? {
        guard let file = tinyasr_file_new(model, language.rawValue, 4, nil, 0) else { return nil }
        defer { tinyasr_file_free(file) }
        tinyasr_file_push(file, Self.silence, Self.silence.count)
        tinyasr_file_push(file, audio, audio.count)
        tinyasr_file_finish(file)
        guard let json = tinyasr_file_next(file) else { return nil }
        return Transcript.firstWord(Data(bytes: json, count: strlen(json)))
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
    private var firstWord: FirstWordPreview?
    private var prefix = [Float]()
    private var nextProbe = 24_000 // 1.5 s of mono 16 kHz PCM.
    private(set) var selectedLanguage: Language?
    private(set) var transcript: Transcript

    init(models: SpeechModels, language: Language, hints: [String], weight: Float = 1.5,
         preferredLanguage: Language = .ru, autoLanguages: [Language] = Language.builtIn,
         previewWordLimit: Int = 0, liveInput: Bool = false, previewFirstWord: Bool = true) throws {
        self.models = models
        self.hints = hints
        self.weight = weight
        transcript = Transcript(previewWordLimit: previewWordLimit, liveInput: liveInput)
        let choices = language == .auto ? Language.allCases.filter {
            autoLanguages.contains($0) && models.isAvailable($0)
        } : [language]
        guard let first = choices.first else { throw RecognitionError.unavailableModels }
        candidates = choices
        preferred = choices.contains(preferredLanguage) ? preferredLanguage : first
        if choices.count == 1 {
            try start(first)
            if liveInput && previewFirstWord && language != .auto { firstWord = FirstWordPreview() }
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
        guard firstWord != nil else { return }
        guard !transcript.hasSpeech, let recognizer, let selectedLanguage else {
            firstWord = nil
            return
        }
        if let word = firstWord?.push(audio, model: recognizer.pointer, language: selectedLanguage) {
            transcript.previewFirstWord(word)
        }
        if firstWord?.finished == true { firstWord = nil }
    }

    func finish() throws -> String {
        if pointer == nil, !prefix.isEmpty { try identify(finishing: true) }
        guard let pointer else { return "" }
        firstWord = nil
        try consume(tinyasr_session_finish(pointer))
        if !transcript.hasSpeech { transcript.previewFirstWord("") }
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
