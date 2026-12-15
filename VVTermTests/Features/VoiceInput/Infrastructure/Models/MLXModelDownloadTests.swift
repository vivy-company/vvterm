import Foundation
import XCTest
@testable import VVTerm

@MainActor
final class MLXModelDownloadTests: XCTestCase {
    func testWhisperDownloadReportsProgressAndRejectsCorruptFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [CorruptConfigProtocol.self]
        let manager = MLXModelManager(
            kind: .whisper,
            selectedModelID: { "mlx-community/whisper-tiny-mlx" },
            storageRoot: root,
            sessionLifecycle: MLXModelSessionLifecycle(configuration: configuration) { $0.invalidateAndCancel() },
            operations: .live
        )
        defer { manager.shutdown() }

        await manager.downloadModel()

        XCTAssertEqual(manager.currentFileBytes, Int64(CorruptConfigProtocol.body.count))
        XCTAssertEqual(manager.state, .failed(MLXModelDownloadError.checksumMismatch.localizedDescription))
        XCTAssertEqual(manager.operationState.phase, .idle)
        XCTAssertFalse(manager.isModelAvailable)
    }
}

private nonisolated final class CorruptConfigProtocol: URLProtocol {
    // Match Whisper Tiny's config size so the download reaches checksum verification.
    static let body = Data(count: 262)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = URLResponse(
            url: url, mimeType: "application/json", expectedContentLength: Self.body.count, textEncodingName: nil
        )
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
