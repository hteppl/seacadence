import Foundation

struct VoiceShortcut: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var phrase: String
    var replacement: String

    static func key(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?…")))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }
}

enum WritingStyle: String, CaseIterable, Codable, Sendable {
    case standard = "Standard"
    case chat = "Chat"
    case singleLine = "Single line"
    case trailingSpace = "Trailing space"

    func apply(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        switch self {
        case .standard: return text
        case .chat:
            return text.hasSuffix(".") && !text.hasSuffix("..") ? String(text.dropLast()) : text
        case .singleLine: return text.split(whereSeparator: \.isNewline).joined(separator: " ")
        case .trailingSpace: return text.last?.isWhitespace == true ? text : text + " "
        }
    }
}

enum RecordingOverlay: String, CaseIterable, Codable, Sendable {
    case waveform = "Waveform"
    case lastThreeWords = "Last 3 words"
    case lastFiveWords = "Last 5 words"
    case lastEightWords = "Last 8 words"
    case hidden = "Hidden"

    var wordLimit: Int {
        switch self {
        case .waveform, .hidden: 0
        case .lastThreeWords: 3
        case .lastFiveWords: 5
        case .lastEightWords: 8
        }
    }
}

struct ApplicationProfile: Codable, Identifiable, Equatable, Sendable {
    let id: String // Bundle identifier.
    let name: String
    var entries: [DictionaryEntry] = []
    var snippets: [VoiceShortcut] = []
    var mode: FormattingMode?
    var style: WritingStyle?
    var smartLayout: SmartLayout?
    var insertionMethod: InsertionMethod?
}

struct Preferences: Codable, Equatable, Sendable {
    var language: Language = .ru
    var mode: FormattingMode = .clean
    var shortcut: Shortcut = .fn
    var entries: [DictionaryEntry] = []
    var microphoneUID: String?
    var preferredLanguage: Language = .ru
    var autoLanguages: [Language] = Language.builtIn
    var handsFreeEnabled = true
    var reinsertEnabled = true
    var reinsertShortcut = ReinsertShortcut.controlCommandV
    var profiles: [ApplicationProfile] = []
    var snippets: [VoiceShortcut] = []
    var style: WritingStyle = .standard
    var insertionMethod: InsertionMethod = .automatic
    var insertionTiming: InsertionTiming = .onRelease
    var smartLayout: SmartLayout = .automatic
    var voiceEditsEnabled = false
    var recordingOverlay: RecordingOverlay = .waveform

    static func load(from store: UserDefaults = .standard) -> Preferences {
        guard let data = store.data(forKey: "settings"),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }

    func save(to store: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { store.set(data, forKey: "settings") }
    }

    func resolved(for bundleID: String?) -> Preferences {
        var result = self
        if let profile = profiles.first(where: { $0.id == bundleID }) {
            result.entries = profile.entries + entries
            result.snippets = profile.snippets + snippets
            result.mode = profile.mode ?? mode
            result.style = profile.style ?? style
            result.insertionMethod = profile.insertionMethod ?? insertionMethod
            result.smartLayout = profile.smartLayout ?? smartLayout
        }
        result.profiles = []
        return result
    }

    var hints: [String] {
        let phrases = mode == .raw ? [] : snippets.map { DictionaryEntry(spoken: "", written: $0.phrase) }
        return Formatting.hints(entries + phrases)
    }

    func formatted(_ raw: String, language detected: Language, using formatter: Formatting? = nil) -> RecognitionResult {
        if mode == .raw { return RecognitionResult(raw: raw, text: raw, language: detected) }
        if !snippets.isEmpty {
            let key = VoiceShortcut.key(raw)
            if !key.isEmpty, let item = snippets.first(where: { VoiceShortcut.key($0.phrase) == key }) {
                return RecognitionResult(raw: raw, text: item.replacement, language: detected, expanded: true)
            }
        }
        let clean = (formatter ?? Formatting(entries: entries)).clean(raw)
        return RecognitionResult(raw: raw, text: mode == .smart ? clean : style.apply(clean), language: detected)
    }
}

// Older settings omit the new keys. Preserve the existing dictionary, language and shortcut.
extension Preferences {
    init(from decoder: Decoder) throws {
        self.init()
        let box = try decoder.container(keyedBy: CodingKeys.self)
        language = try box.decodeIfPresent(Language.self, forKey: .language) ?? language
        mode = try box.decodeIfPresent(FormattingMode.self, forKey: .mode) ?? mode
        shortcut = try box.decodeIfPresent(Shortcut.self, forKey: .shortcut) ?? shortcut
        entries = try box.decodeIfPresent([DictionaryEntry].self, forKey: .entries) ?? []
        microphoneUID = try box.decodeIfPresent(String.self, forKey: .microphoneUID)
        preferredLanguage = try box.decodeIfPresent(Language.self, forKey: .preferredLanguage) ?? (language == .auto ? .ru : language)
        autoLanguages = try box.decodeIfPresent([Language].self, forKey: .autoLanguages) ?? Language.builtIn
        handsFreeEnabled = try box.decodeIfPresent(Bool.self, forKey: .handsFreeEnabled) ?? true
        reinsertEnabled = try box.decodeIfPresent(Bool.self, forKey: .reinsertEnabled) ?? true
        reinsertShortcut = try box.decodeIfPresent(ReinsertShortcut.self, forKey: .reinsertShortcut) ?? .controlCommandV
        profiles = try box.decodeIfPresent([ApplicationProfile].self, forKey: .profiles) ?? []
        snippets = try box.decodeIfPresent([VoiceShortcut].self, forKey: .snippets) ?? []
        style = try box.decodeIfPresent(WritingStyle.self, forKey: .style) ?? .standard
        insertionMethod = try box.decodeIfPresent(InsertionMethod.self, forKey: .insertionMethod) ?? .automatic
        insertionTiming = (try? box.decode(InsertionTiming.self, forKey: .insertionTiming)) ?? .onRelease
        smartLayout = try box.decodeIfPresent(SmartLayout.self, forKey: .smartLayout) ?? .automatic
        voiceEditsEnabled = try box.decodeIfPresent(Bool.self, forKey: .voiceEditsEnabled) ?? false
        recordingOverlay = try box.decodeIfPresent(RecordingOverlay.self, forKey: .recordingOverlay) ?? .waveform
    }
}

struct RecognitionResult: Sendable {
    let raw: String
    let text: String
    let language: Language
    var expanded = false
    var beforeParagraphs: String?
}
