import AVFAudio
import Dispatch
import Foundation
import Testing
import os
@testable import Seacadence

struct MicrophoneTests {
    private final class Capture: Sendable {
        private let storage = OSAllocatedUnfairLock(initialState: (samples: [Float](), errors: 0))
        var samples: [Float] { storage.withLock { $0.samples } }
        var errors: Int { storage.withLock { $0.errors } }

        func stream(format: AVAudioFormat) throws -> MicrophoneStream {
            try MicrophoneStream(
                format: format,
                onSamples: { block in self.storage.withLock { $0.samples += block } },
                onError: { self.storage.withLock { $0.errors += 1 } }
            )
        }
    }

    @Test(arguments: [44_100, 48_000])
    func stereoKeepsTailAndUsesBothChannels(rate: Int) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2))
        let capture = Capture()
        let stream = try capture.stream(format: format)
        let size = AVAudioFrameCount(rate / 10)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: size))
        buffer.frameLength = size
        let channels = try #require(buffer.floatChannelData)
        for block in 0..<4 {
            for frame in 0..<Int(size) {
                channels[0][frame] = block == 0 ? 0.4 : 0
                channels[1][frame] = block == 3 ? -0.4 : 0
            }
            stream.receive(frames: size, data: buffer.audioBufferList)
        }
        stream.close(flush: true)
        let samples = capture.samples
        #expect(capture.errors == 0)
        try #require(abs(samples.count - 6_400) <= 1)
        #expect(samples[800] > 0.1)
        #expect(abs(samples[2_400]) < 0.001)
        #expect(samples[samples.count - 8] < -0.1)
    }

    @Test(arguments: [96_000, 176_400, 192_000])
    func highRateInputPreservesSpeechBandLevel(rate: Int) throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1))
        let capture = Capture()
        let stream = try capture.stream(format: format)
        let frames = AVAudioFrameCount(rate / 50)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channel = try #require(buffer.floatChannelData?[0])
        // Forty complete cycles per 20 ms block, with no gaps at the boundaries.
        for i in 0..<Int(frames) {
            channel[i] = Float(0.7 * sin(2 * Double.pi * 2_000 * Double(i) / Double(rate)))
        }
        for _ in 0..<10 { stream.receive(frames: frames, data: buffer.audioBufferList) }
        stream.close(flush: true)
        let samples = capture.samples
        #expect(capture.errors == 0)
        try #require(abs(samples.count - 3_200) <= 1)
        let body = samples.dropFirst(64).dropLast(64)
        let power = body.reduce(0.0) { $0 + Double($1 * $1) } / Double(body.count)
        #expect(abs(sqrt(2 * power) - 0.7) < 0.02)
    }

    @Test func monoPreservesOrderAndClampsInvalidSamples() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let capture = Capture()
        let stream = try capture.stream(format: format)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 5))
        buffer.frameLength = 5
        let channel = try #require(buffer.floatChannelData?[0])
        for value: Float in [0.2, 0.5] {
            channel.update(from: [-1.5, value, .nan, 2, .infinity], count: 5)
            stream.receive(frames: 5, data: buffer.audioBufferList)
        }
        stream.close(flush: true)
        stream.close(flush: true)
        #expect(capture.errors == 0)
        #expect(capture.samples == [-1, 0.2, 0, 1, 0, -1, 0.5, 0, 1, 0])
    }

    @Test func interruptedSessionReportsOnlyOneError() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let capture = Capture()
        let stream = try capture.stream(format: format)
        stream.interrupt()
        stream.interrupt()
        stream.close(flush: true)
        #expect(capture.errors == 1)
        #expect(capture.samples.isEmpty)
    }

    @Test func streamsBeforeReleaseAndReusesSlots() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let received = DispatchSemaphore(value: 0)
        let samples = OSAllocatedUnfairLock(initialState: [Float]())
        let stream = try MicrophoneStream(
            format: format,
            onSamples: { block in
                samples.withLock { $0 += block }
                received.signal()
            },
            onError: { Issue.record("Unexpected audio interruption") }
        )
        defer { stream.close(flush: false) }
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128))
        let channel = try #require(buffer.floatChannelData?[0])
        var expected = [Float]()
        for index in 1...40 {
            buffer.frameLength = AVAudioFrameCount(20 + index)
            let block = [Float](repeating: Float(index) / 64, count: Int(buffer.frameLength))
            channel.update(from: block, count: block.count)
            stream.receive(frames: buffer.frameLength, data: buffer.audioBufferList)
            try #require(received.wait(timeout: .now() + 2) == .success)
            expected += block
        }
        #expect(samples.withLock { $0 } == expected)
    }

    @Test func rejectsMismatchedInput() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let capture = Capture()
        let stream = try capture.stream(format: format)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32))
        buffer.frameLength = 32
        stream.receive(frames: 64, data: buffer.audioBufferList)
        stream.close(flush: true)
        #expect(capture.errors == 1)
        #expect(capture.samples.isEmpty)
    }
}
