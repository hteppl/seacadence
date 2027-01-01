import Combine
import CryptoKit
import Foundation
import os

@MainActor
final class SmartModel: ObservableObject {
    enum Phase: Equatable {
        case idle, checking, downloading(Double), validating, removing
    }

    nonisolated static var file: URL {
        URL.applicationSupportDirectory.appending(path: "Seacadence/Models/Qwen3.5-2B-Q4_K_M.gguf")
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var isInstalled = false
    @Published private(set) var error: String?
    @Published private(set) var hasFile = false

    private let store: SmartModelStore
    private var transfer: Task<Void, Error>?
    private var current: UUID?

    init(store: SmartModelStore = SmartModelStore(file: SmartModel.file)) {
        self.store = store
    }

    func verify() async {
        guard phase == .idle else { return }
        phase = .checking
        error = nil
        defer { phase = .idle }
        do {
            isInstalled = try await store.verify()
            hasFile = isInstalled
        } catch is CancellationError {
            return
        } catch {
            isInstalled = false
            hasFile = true
            self.error = "The model couldn’t be verified. Download it again."
        }
    }

    func download() async {
        guard phase == .idle, !isInstalled else { return }
        let id = UUID()
        current = id
        error = nil
        phase = .downloading(0)
        let task = Task { [store, weak self] in
            try await store.install { [weak self] progress in
                Task { @MainActor in
                    guard let self, self.current == id,
                          case .downloading(let previous) = self.phase, progress > previous else { return }
                    self.phase = progress == 1 ? .validating : .downloading(progress)
                }
            }
        }
        transfer = task
        defer {
            transfer = nil
            current = nil
            phase = .idle
        }
        do {
            try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            hasFile = true
            isInstalled = true
        } catch {
            guard !task.isCancelled else { return }
            switch error {
            case SmartModelStore.Failure.integrity:
                self.error = "The download failed verification. Try again."
            case CocoaError.fileWriteOutOfSpace:
                self.error = "Free up 1.28 GB on this Mac and try again."
            case is URLError, SmartModelStore.Failure.download:
                self.error = "Couldn’t download the model. Check your connection and try again."
            default:
                self.error = "Couldn’t save the model. Check disk space and folder access."
            }
        }
    }

    func cancel() { transfer?.cancel() }

    func remove() async {
        guard phase == .idle, hasFile else { return }
        phase = .removing
        defer { phase = .idle }
        do {
            try await store.remove()
            isInstalled = false
            hasFile = false
            error = nil
        } catch {
            self.error = "Couldn’t remove the model. Check folder access."
        }
    }
}

actor SmartModelStore {
    typealias Failure = ModelDownload.Failure

    struct Artifact: Sendable {
        let source: URL
        let bytes: Int64
        let checksum: String

        static let qwen = Artifact(
            source: URL(string: "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/" +
                "f6d5376be1edb4d416d56da11e5397a961aca8ae/Qwen3.5-2B-Q4_K_M.gguf")!,
            bytes: 1_280_835_840,
            checksum: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223"
        )
    }

    private let file: URL
    private let artifact: Artifact
    private let configuration: URLSessionConfiguration

    init(file: URL, artifact: Artifact = .qwen, configuration: URLSessionConfiguration = .ephemeral) {
        self.file = file
        self.artifact = artifact
        self.configuration = configuration
    }

    func verify() throws -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        try validate(file)
        return true
    }

    private func validate(_ url: URL) throws {
        let metadata = try FileManager.default.attributesOfItem(atPath: url.path)
        guard metadata[.type] as? FileAttributeType == .typeRegular,
              metadata[.size] as? Int64 == artifact.bytes else { throw Failure.integrity }

        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            let data = try autoreleasepool { try input.read(upToCount: 1 << 20) }
            guard let data, !data.isEmpty else { break }
            hash.update(data: data)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == artifact.checksum else { throw Failure.integrity }
    }

    func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        try Task.checkCancellation()
        let directory = file.deletingLastPathComponent()
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let capacity = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        if let available = capacity?.volumeAvailableCapacityForImportantUsage, available < artifact.bytes {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let staging = directory.appending(path: ".\(UUID().uuidString).partial")
        defer { try? manager.removeItem(at: staging) }
        try await ModelDownload.fetch(artifact.source, to: staging, size: artifact.bytes,
                                      configuration: configuration, progress: progress)

        progress(1)
        try validate(staging)
        try Task.checkCancellation()
        // The staging file is a sibling, so a failed verification never replaces the old file.
        if manager.fileExists(atPath: file.path) {
            guard try isRegularFile() else { throw Failure.integrity }
            _ = try manager.replaceItemAt(file, withItemAt: staging)
        } else {
            try manager.moveItem(at: staging, to: file)
        }
    }

    private func isRegularFile() throws -> Bool {
        let metadata = try FileManager.default.attributesOfItem(atPath: file.path)
        return metadata[.type] as? FileAttributeType == .typeRegular
    }

    func remove() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        guard try isRegularFile() else { throw Failure.integrity }
        try FileManager.default.removeItem(at: file)
    }
}

// Both kinds of model have pinned sizes. Reject oversized responses during
// transfer rather than letting an unexpected response fill the disk.
// URLSession delivers these callbacks in order on its serial delegate queue.
final class ModelDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    enum Failure: Error { case download, integrity }

    static func fetch(_ source: URL, to staging: URL, size: Int64,
                      configuration: URLSessionConfiguration = .ephemeral,
                      progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try Task.checkCancellation()
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let active = OSAllocatedUnfairLock(initialState: URLSessionDownloadTask?.none)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                let task = session.downloadTask(with: source)
                task.delegate = ModelDownload(file: staging, size: size, progress: progress, done: done)
                active.withLock { $0 = task }
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: { active.withLock { $0 }?.cancel() }
    }

    private let file: URL
    private let size: Int64
    private let progress: @Sendable (Double) -> Void
    private let done: CheckedContinuation<Void, Error>
    private var failure: Error?

    private init(file: URL, size: Int64, progress: @escaping @Sendable (Double) -> Void, done: CheckedContinuation<Void, Error>) {
        self.file = file
        self.size = size
        self.progress = progress
        self.done = done
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData count: Int64, totalBytesWritten total: Int64, totalBytesExpectedToWrite expected: Int64) {
        if (downloadTask.response as? HTTPURLResponse)?.statusCode != 200 {
            failure = Failure.download
        } else if total > size || (expected > 0 && expected != size) {
            failure = Failure.integrity
        }
        if failure != nil {
            downloadTask.cancel()
        } else if total < size, total >> 20 != (total - count) >> 20 {
            progress(Double(total) / Double(size))
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard failure == nil else { return }
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else {
            failure = Failure.download
            return
        }
        do {
            let metadata = try FileManager.default.attributesOfItem(atPath: location.path)
            guard metadata[.size] as? Int64 == size else { throw Failure.integrity }
            try FileManager.default.moveItem(at: location, to: file)
        }
        catch { failure = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error { done.resume(throwing: error) }
        else { done.resume() }
    }
}
