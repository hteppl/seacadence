import AVFAudio
import Foundation

@MainActor
final class Microphone {
    var deviceUID: String?
    private var engine: AVAudioEngine?
    private var stream: MicrophoneStream?
    private var observer: NSObjectProtocol?

    func start(
        onSamples: @escaping @Sendable ([Float]) -> Void,
        onError: @escaping @Sendable () -> Void
    ) throws {
        guard engine == nil else { throw MicrophoneError.alreadyRunning }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        if let deviceUID { try InputDevice.select(uid: deviceUID, on: input) }
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
            throw MicrophoneError.noInput
        }

        // A sink receives every hardware block. A recording tap can still have
        // ~100 ms of speech buffered when the user releases the shortcut.
        let format = input.outputFormat(forBus: 0)
        let stream = try MicrophoneStream(format: format, onSamples: onSamples, onError: onError)
        let sink = AVAudioSinkNode { @Sendable _, frames, data in
            stream.receive(frames: frames, data: data)
            return noErr
        }
        engine.attach(sink)
        engine.connect(input, to: sink, format: format)
        self.engine = engine
        self.stream = stream
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak stream] _ in
            stream?.interrupt()
        }
        do {
            try engine.start()
        } catch {
            cancel()
            throw error
        }
    }

    func stop() { end(flush: true) }

    func cancel() { end(flush: false) }

    private func end(flush: Bool) {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
            self.observer = nil
        }
        engine?.stop()
        stream?.close(flush: flush)
        engine = nil
        stream = nil
    }
}

private enum MicrophoneError: Error {
    case alreadyRunning, noInput, conversion
}

// Single producer (audio I/O thread), single consumer (serial conversion queue).
// Each slot belongs to exactly one side, transferred via the two semaphores.
// The I/O thread never waits for conversion, allocates a buffer or calls ASR.
final class MicrophoneStream: @unchecked Sendable {
    private static let capacity: AVAudioFrameCount = 8_192
    private static let slotCount = 16

    private final class Slot {
        let buffer: AVAudioPCMBuffer
        let planes: UnsafeMutableAudioBufferListPointer
        var frames: AVAudioFrameCount = 0

        init(format: AVAudioFormat) throws {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
                throw MicrophoneError.conversion
            }
            self.buffer = buffer
            planes = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        }
    }

    private let slots: [Slot]
    private let bytesPerFrame: Int
    private let free = DispatchSemaphore(value: slotCount)
    private let ready = DispatchSemaphore(value: 0)
    private let interrupted = DispatchSemaphore(value: 0)
    private var writeIndex = 0

    private let queue = DispatchQueue(label: "Seacadence.audio", qos: .userInitiated)
    private let wake: DispatchSourceUserDataOr
    private let converter: AVAudioConverter
    private let output: AVAudioPCMBuffer
    private let onSamples: @Sendable ([Float]) -> Void
    private let onError: @Sendable () -> Void
    private var readIndex = 0
    private var closed = false

    init(
        format: AVAudioFormat,
        onSamples: @escaping @Sendable ([Float]) -> Void,
        onError: @escaping @Sendable () -> Void
    ) throws {
        guard format.sampleRate > 0, format.channelCount > 0, format.commonFormat != .otherFormat,
              let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let converter = AVAudioConverter(from: format, to: mono),
              let output = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 2_048)
        else { throw MicrophoneError.conversion }
        converter.downmix = true
        // At large downsampling ratios the default filter attenuates even
        // speech-band frequencies (about 25% at 192 kHz → 16 kHz).
        if format.sampleRate > 48_000 { converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue }
        self.converter = converter
        self.output = output
        self.onSamples = onSamples
        self.onError = onError
        bytesPerFrame = Int(format.streamDescription.pointee.mBytesPerFrame)
        slots = try (0..<Self.slotCount).map { _ in try Slot(format: format) }
        wake = DispatchSource.makeUserDataOrSource(queue: queue)
        wake.setEventHandler { [weak self] in self?.drain() }
        wake.activate()
    }

    deinit {
        // Cancellation and conversion errors can leave occupied slots.
        while ready.wait(timeout: .now()) == .success { free.signal() }
    }

    func receive(frames: AVAudioFrameCount, data: UnsafePointer<AudioBufferList>) {
        guard frames > 0 else { return }
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: data))
        guard frames <= Self.capacity, free.wait(timeout: .now()) == .success else {
            interrupt()
            return
        }
        let slot = slots[writeIndex]
        guard source.count == slot.planes.count else {
            free.signal()
            interrupt()
            return
        }
        let bytes = Int(frames) * bytesPerFrame
        for index in source.indices {
            guard source[index].mDataByteSize == bytes, let input = source[index].mData,
                  let target = slot.planes[index].mData else {
                free.signal()
                interrupt()
                return
            }
            target.copyMemory(from: input, byteCount: bytes)
        }
        slot.frames = frames
        writeIndex = (writeIndex + 1) % Self.slotCount
        ready.signal()
        wake.or(data: 1)
    }

    func interrupt() {
        interrupted.signal()
        wake.or(data: 1)
    }

    // Stop the audio engine first. Drain synchronously because the last wake
    // may still be coalesced with another callback when stop() is called.
    func close(flush: Bool) {
        wake.cancel()
        queue.sync {
            if flush { drain(finishing: true) }
            closed = true
        }
    }

    private func fail() {
        guard !closed else { return }
        closed = true
        onError()
    }

    private func drain(finishing: Bool = false) {
        guard !closed else { return }
        if interrupted.wait(timeout: .now()) == .success {
            fail()
            return
        }
        do {
            while ready.wait(timeout: .now()) == .success {
                defer { free.signal() }
                let slot = slots[readIndex]
                readIndex = (readIndex + 1) % Self.slotCount
                slot.buffer.frameLength = slot.frames
                try convert(slot.buffer)
            }
            if finishing { try convert(nil) }
        } catch {
            fail()
        }
    }

    private func convert(_ buffer: AVAudioPCMBuffer?) throws {
        // AVAudioConverter invokes its input block synchronously, potentially
        // several times. Each input must be consumed exactly once.
        nonisolated(unsafe) var pending = buffer
        let empty: AVAudioConverterInputStatus = buffer == nil ? .endOfStream : .noDataNow
        while true {
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                guard let next = pending else {
                    state.pointee = empty
                    return nil
                }
                pending = nil
                state.pointee = .haveData
                return next
            }
            guard status != .error, let channel = output.floatChannelData?[0] else {
                throw error ?? MicrophoneError.conversion
            }
            if output.frameLength > 0 {
                let samples = UnsafeBufferPointer(start: channel, count: Int(output.frameLength))
                onSamples(samples.map { $0.isFinite ? min(1, max(-1, $0)) : 0 })
            }
            if status != .haveData { return }
        }
    }
}
