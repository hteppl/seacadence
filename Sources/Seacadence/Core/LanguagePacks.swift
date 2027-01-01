import CryptoKit
import Foundation
import zlib

enum Language: String, CaseIterable, Codable, Sendable {
    case auto, ru, en, uk, fr, de, es, it, pt, pl, cs, sk

    static let builtIn: [Language] = [.ru, .en, .uk]

    static func available(in packs: Set<LanguagePack>) -> [Language] {
        builtIn + LanguagePack.allCases.filter(packs.contains).flatMap(\.languages)
    }

    var name: String {
        switch self {
        case .auto: "Auto"
        case .ru: "Russian"
        case .en: "English"
        case .uk: "Ukrainian"
        case .fr: "French"
        case .de: "German"
        case .es: "Spanish"
        case .it: "Italian"
        case .pt: "Portuguese"
        case .pl: "Polish"
        case .cs: "Czech"
        case .sk: "Slovak"
        }
    }

    var pack: LanguagePack? { LanguagePack.allCases.first { $0.languages.contains(self) } }
}

enum LanguagePack: String, CaseIterable, Sendable {
    case frDe = "fr-de"
    case esItPt = "en-es-it-pt"
    case plCsSk = "pl-cs-sk"

    var languages: [Language] {
        switch self {
        case .frDe: [.fr, .de]
        case .esItPt: [.es, .it, .pt] // English always uses the built-in model.
        case .plCsSk: [.pl, .cs, .sk]
        }
    }

    var url: URL {
        let revision = "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239"
        return URL(string: "https://huggingface.co/TelegramMessenger/TinyASR/resolve/\(revision)/models/\(rawValue).tzf.gz")!
    }

    var downloadSize: Int {
        switch self {
        case .frDe: 32_274_593
        case .esItPt: 32_201_841
        case .plCsSk: 31_813_763
        }
    }

    fileprivate var archiveHash: String {
        switch self {
        case .frDe: "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226"
        case .esItPt: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20"
        case .plCsSk: "66ecf9a7b787e9dc77e8b1eb56357e38f309101ea8c531825b34961f8da891fd"
        }
    }

    fileprivate var modelHash: String {
        switch self {
        case .frDe: "18d414e8063fc51930fde88790432d1072043f8a23962c494371471d3cdbb4dc"
        case .esItPt: "93d31b5893148bc52012611ad0075fd84d1b51eee5b32bac8fca39fa1c8afdf3"
        case .plCsSk: "85fe86f3c4dd21c290d8e564def1b3c0b45c92590a39f17baf3205d16189ca84"
        }
    }
}

/// Only a user-initiated download can use the network. The speech worker reads
/// complete, verified files and never waits on the download actor.
actor LanguagePacks {
    typealias Failure = ModelDownload.Failure

    static let shared = LanguagePacks(directory: URL.applicationSupportDirectory
        .appending(path: "Seacadence/Models", directoryHint: .isDirectory))

    let directory: URL

    init(directory: URL) { self.directory = directory }

    nonisolated func file(_ pack: LanguagePack) -> URL {
        directory.appending(path: "\(pack.rawValue).tzf")
    }

    nonisolated func verified(_ pack: LanguagePack) -> Bool {
        let url = file(pack)
        guard Self.isRegularFile(url),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        return Self.hash(data) == pack.modelHash
    }

    private nonisolated static func isRegularFile(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeRegular
    }

    func installed() -> Set<LanguagePack> { Set(LanguagePack.allCases.filter(verified)) }

    func download(_ pack: LanguagePack) async throws {
        let archive = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).tzf.gz")
        defer { try? FileManager.default.removeItem(at: archive) }
        try await ModelDownload.fetch(pack.url, to: archive, size: Int64(pack.downloadSize))
        try install(pack, archive: archive)
    }

    func install(_ pack: LanguagePack, archive: URL) throws {
        try Task.checkCancellation()
        guard Self.isRegularFile(archive) else { throw Failure.integrity }
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard data.count == pack.downloadSize, Self.hash(data) == pack.archiveHash,
              let gzip = gzopen(archive.path, "rb") else { throw Failure.integrity }
        defer { gzclose(gzip) }
        var model = Data()
        model.reserveCapacity(40_000_000)
        var chunk = [UInt8](repeating: 0, count: 128 * 1024)
        while true {
            try Task.checkCancellation()
            let count = chunk.withUnsafeMutableBytes { gzread(gzip, $0.baseAddress, UInt32($0.count)) }
            guard count >= 0 else { throw Failure.integrity }
            if count == 0 { break }
            model.append(chunk, count: Int(count))
        }
        guard Self.hash(model) == pack.modelHash else { throw Failure.integrity }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try model.write(to: file(pack), options: .atomic)
    }

    func remove(_ pack: LanguagePack) throws {
        try Task.checkCancellation()
        let url = file(pack)
        // removeItem recursively deletes directories. Only an installed file is ours.
        guard Self.isRegularFile(url) else { throw Failure.integrity }
        try FileManager.default.removeItem(at: url)
    }

    private nonisolated static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
