// SPDX-License-Identifier: Apache-2.0
import CryptoKit
import Foundation

/// Reads catalogues and downloads their files. Redirects are not followed, so everything comes
/// from the server the user chose.
public final class CatalogClient: Sendable {
    private static let maxCatalogBytes: Int64 = 5 * 1024 * 1024

    private let format: CatalogFormat
    private let configuration: URLSessionConfiguration

    public init(
        format: CatalogFormat = CatalogV1(), configuration: URLSessionConfiguration = .ephemeral
    ) {
        self.format = format
        configuration.timeoutIntervalForRequest = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.configuration = configuration
    }

    public func entries(of server: ServerAddress) async throws -> [CatalogEntry] {
        let folder = FileManager.default.temporaryDirectory
        let file = folder.appendingPathComponent("catalogue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await fetch(
            server.url(format.path), to: file, limit: Self.maxCatalogBytes,
            tooLarge: CatalogError.tooLarge)
        return try format.parse(Data(contentsOf: file), server: server)
    }

    /// Downloads a file and checks its size and SHA-256.
    public func download(_ asset: CatalogAsset, to file: URL) async throws {
        let received = try await fetch(
            asset.url, to: file, limit: asset.bytes, tooLarge: CatalogError.sizeMismatch)
        guard received.bytes == asset.bytes else { throw CatalogError.sizeMismatch }
        guard received.sha256 == asset.sha256 else { throw CatalogError.checksumMismatch }
    }

    private func fetch(
        _ url: URL, to file: URL, limit: Int64, tooLarge: CatalogError
    ) async throws -> FileReceiver.Received {
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let receiver = FileReceiver(
            output: try FileHandle(forWritingTo: file), limit: limit, tooLarge: tooLarge)
        let session = URLSession(
            configuration: configuration, delegate: receiver, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                receiver.start(continuation)
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }
}

/// Writes a response to a file as it arrives and stops as soon as it is longer than it should be.
/// URLSession calls the delegate methods one after another.
private final class FileReceiver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Received {
        let bytes: Int64
        let sha256: String
    }

    private let output: FileHandle
    private let limit: Int64
    private let tooLarge: CatalogError
    private var continuation: CheckedContinuation<Received, Error>?
    private var sha256 = SHA256()
    private var bytes: Int64 = 0
    private var failure: Error?

    init(output: FileHandle, limit: Int64, tooLarge: CatalogError) {
        self.output = output
        self.limit = limit
        self.tooLarge = tooLarge
    }

    /// Call before the task starts.
    func start(_ continuation: CheckedContinuation<Received, Error>) {
        self.continuation = continuation
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code != 200 { failure = HTTPStatusError(code: code) }
        completionHandler(failure == nil ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        bytes += Int64(data.count)
        do {
            if bytes > limit { throw tooLarge }
            try output.write(contentsOf: data)
            sha256.update(data: data)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?
    ) {
        do {
            try output.close()
        } catch {
            failure = failure ?? error
        }
        if let error = failure ?? error {
            continuation?.resume(throwing: error)
        } else {
            let digest = sha256.finalize().map { String(format: "%02x", $0) }.joined()
            continuation?.resume(returning: Received(bytes: bytes, sha256: digest))
        }
        continuation = nil
    }
}
