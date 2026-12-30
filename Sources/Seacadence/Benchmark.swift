import AVFoundation
import Foundation

/// Only an explicit file transcription prints speech. Nothing uses the microphone in this mode.
enum Benchmark {
    enum Failure: Error { case usage, expectedMono16kHz }

    static func run(_ arguments: [String]) throws {
        guard arguments.count >= 2, let language = Language(rawValue: arguments[1]) else { throw Failure.usage }
        var hints: [String] = []
        var weight: Float = 1.5
        var runs = 1
        var preferred = Language.ru
        var candidates = Language.builtIn
        var options = arguments.dropFirst(2).makeIterator()
        while let option = options.next() {
            guard let value = options.next() else { throw Failure.usage }
            switch option {
            case "--hint": hints.append(value)
            case "--preferred":
                guard let choice = Language(rawValue: value), choice != .auto else { throw Failure.usage }
                preferred = choice
            case "--languages":
                candidates = try value.components(separatedBy: ",").map {
                    guard let code = Language(rawValue: $0), code != .auto else { throw Failure.usage }
                    return code
                }
            case "--weight":
                guard let score = Float(value), (0...5).contains(score) else { throw Failure.usage }
                weight = score
            case "--runs":
                guard let count = Int(value), (1...100).contains(count) else { throw Failure.usage }
                runs = count
            default: throw Failure.usage
            }
        }

        let file = try AVAudioFile(forReading: URL(fileURLWithPath: arguments[0]))
        let format = file.processingFormat
        guard format.channelCount == 1, format.sampleRate == 16000,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 640) else {
            throw Failure.expectedMono16kHz
        }
        let start = now()
        let models = try SpeechModels()
        print("model_load_ms=\(ms(since: start))")
        for run in 1...runs {
            file.framePosition = 0
            let begin = now()
            let session = try SpeechSession(models: models, language: language, hints: hints, weight: weight,
                                            preferredLanguage: preferred, autoLanguages: candidates)
            var first: String?
            while file.framePosition < file.length {
                try file.read(into: buffer)
                guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
                try session.push(Array(UnsafeBufferPointer(start: data[0], count: Int(buffer.frameLength))))
                if first == nil && session.transcript.hasSpeech {
                    first = "\(Int(file.framePosition / 16))"
                }
            }
            let end = now()
            let text = try session.finish()
            let finish = ms(since: end)
            print("run=\(run) language=\(session.selectedLanguage?.rawValue ?? "-") audio_ms=\(file.framePosition / 16) first_audio_ms=\(first ?? "-") total_ms=\(ms(since: begin)) finish_ms=\(finish)")
            if run == 1 { print(text) }
        }
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    private static func ms(since start: TimeInterval) -> String { String(format: "%.1f", (now() - start) * 1000) }
}
