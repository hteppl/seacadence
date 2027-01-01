import Darwin
import Foundation

/// A snapshot of saved dictations only. Daily totals can cover times when History was off.
struct HistoryExport: Sendable {
    enum Format: String, CaseIterable, Sendable {
        case text = "Plain text"
        case json = "JSON"

        var fileExtension: String { self == .json ? "json" : "txt" }
    }

    let entries: [ActivityStore.Entry]

    func content(for format: Format) throws -> String {
        switch format {
        case .text:
            var result = ""
            for entry in entries {
                try Task.checkCancellation()
                if !result.isEmpty { result += "\n\n────────────────────────────────\n\n" }
                let app = entry.application.map { "  ·  \($0)" } ?? ""
                let date = Self.timestamp(entry.date).replacingOccurrences(of: "T", with: " ")
                    .replacingOccurrences(of: "Z", with: " UTC")
                result += """
                \(date)  ·  \(entry.language.name) (\(entry.language.rawValue))\(app)
                ID  \(entry.id.uuidString)

                \(entry.text)
                """
            }
            return result
        case .json:
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .custom { date, encoder in
                try Task.checkCancellation()
                var container = encoder.singleValueContainer()
                try container.encode(Self.timestamp(date))
            }
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            return String(decoding: try encoder.encode(entries), as: UTF8.self)
        }
    }

    private static func timestamp(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    static func write(_ content: String, to destination: URL) throws {
        try PrivateFile.write(Data(content.utf8), to: destination)
    }
}

// Keep both activity and exported text private from creation, even when the
// destination directory is shared. Only replace a file after a complete write.
enum PrivateFile {
    static func write(_ data: Data, to destination: URL) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)")
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try file.write(contentsOf: data)
            try file.close()
            guard rename(temporary.path, destination.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}
