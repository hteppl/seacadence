import CryptoKit
import Foundation
import Testing
@testable import Seacadence

// Intercept all test requests in memory, including cancellation mid-transfer.
private final class ModelProtocol: URLProtocol, @unchecked Sendable {
    static let chunk = Data(repeating: 0x61, count: 1 << 20)
    static let file = chunk + chunk
    static let checksum = SHA256.hash(data: file).map { String(format: "%02x", $0) }.joined()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let scenario = url.lastPathComponent
        let status = scenario == "forbidden" ? 403 : 200
        let bytes = scenario == "truncated" ? Self.chunk.count : Self.file.count
        let headers = scenario == "oversized" ? [:] : ["Content-Length": String(bytes)]
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.chunk)
        if scenario == "stall" { return }
        if scenario == "oversized" {
            client?.urlProtocol(self, didLoad: Self.file)
            return // Require cancellation before the server closes the stream.
        }
        if scenario != "truncated" {
            let second = scenario == "corrupt" ? Data(count: Self.chunk.count) : Self.chunk
            client?.urlProtocol(self, didLoad: second)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
struct SmartModelTests {
    private let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var file: URL { directory.appending(path: "model.gguf") }

    private func makeModel(_ scenario: String = "valid") -> SmartModel {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ModelProtocol.self]
        configuration.timeoutIntervalForResource = 5
        let artifact = SmartModelStore.Artifact(
            source: URL(string: "https://example.invalid/\(scenario)")!,
            bytes: Int64(ModelProtocol.file.count), checksum: ModelProtocol.checksum
        )
        return SmartModel(store: SmartModelStore(file: file, artifact: artifact, configuration: configuration))
    }

    @Test func verifyDoesNotDownloadOrCreateFolders() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel()
        await model.verify()
        #expect(!model.isInstalled)
        #expect(!model.hasFile)
        #expect(model.error == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func explicitDownloadVerifyAndRemove() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel()
        await model.download()
        #expect(model.phase == .idle)
        #expect(model.error == nil)
        try #require(model.isInstalled)
        #expect(try Data(contentsOf: file) == ModelProtocol.file)
        let reopened = makeModel()
        await reopened.verify()
        #expect(reopened.isInstalled)
        await reopened.remove()
        #expect(!reopened.isInstalled)
        #expect(reopened.error == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test(arguments: ["corrupt", "truncated", "forbidden"])
    func failurePreservesPreviousFileAndDiscardsStaging(_ scenario: String) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let previous = Data(repeating: 0x62, count: ModelProtocol.file.count)
        try previous.write(to: file)
        let model = makeModel(scenario)
        await model.verify()
        #expect(!model.isInstalled && model.hasFile)
        #expect(model.error != nil)
        await model.download()
        #expect(!model.isInstalled)
        #expect(model.error != nil)
        #expect(try Data(contentsOf: file) == previous)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == [file.lastPathComponent])
    }

    @Test func validDownloadReplacesDamagedFile() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("damaged".utf8).write(to: file)
        let model = makeModel()
        await model.verify()
        #expect(!model.isInstalled)
        await model.download()
        #expect(model.isInstalled)
        #expect(model.error == nil)
        #expect(try Data(contentsOf: file) == ModelProtocol.file)
    }

    @Test func oversizedResponseIsStoppedEvenWithoutContentLength() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ModelProtocol.self]
        configuration.timeoutIntervalForResource = 5
        let source = try #require(URL(string: "https://example.invalid/oversized"))
        await #expect(throws: ModelDownload.Failure.integrity) {
            try await ModelDownload.fetch(source, to: file, size: Int64(ModelProtocol.file.count),
                                          configuration: configuration)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func cancellationAfterProgressLeavesNoInstalledFile() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel("stall")
        let download = Task { await model.download() }
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline, model.phase != .downloading(0.5) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.phase == .downloading(0.5))
        model.cancel()
        await download.value
        #expect(model.phase == .idle)
        #expect(!model.isInstalled)
        #expect(model.error == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func removeNeverDeletesADirectory() async throws {
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let otherFile = file.appending(path: "other")
        try Data("preserve".utf8).write(to: otherFile)
        let model = makeModel()
        await model.verify()
        await model.remove()
        #expect(!model.isInstalled && model.hasFile)
        #expect(model.error != nil)
        #expect(FileManager.default.fileExists(atPath: otherFile.path))
    }
}
