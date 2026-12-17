import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Streams a URL to a file on disk, reporting progress and optionally verifying a SHA-256.
///
/// Each download uses a dedicated `URLSession` (built from the configuration of the session
/// passed to `init`) whose data delegate writes the body straight to a `FileHandle`, so large
/// runtime tarballs are never held in memory. `file://` URLs are copied directly.
///
/// Only `https` URLs (and local `file://` URLs, used by tests and local installs) are accepted;
/// anything else is refused with `DecanterError.downloadFailed("insecure URL …")`, and an HTTPS
/// download that redirects to a non-HTTPS URL is stopped.
public final class Downloader: @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Downloads to `destination` (overwrites). Calls progress(0...1) when total size is known.
    /// If expectedSHA256 is non-nil, verifies and throws DecanterError.checksumMismatch.
    public func download(from url: URL, to destination: URL, expectedSHA256: String? = nil,
                         progress: (@Sendable (Double) -> Void)? = nil) async throws {
        try Downloader.checkAllowed(url)
        let fm = FileManager.default
        let directory = destination.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let partial = directory.appendingPathComponent(
            ".\(destination.lastPathComponent).\(UUID().uuidString).part")

        do {
            if url.isFileURL {
                try fm.copyItem(at: url, to: partial)
                progress?(1.0)
            } else {
                try await fetch(url, to: partial, progress: progress)
            }
            try Task.checkCancellation()

            if let expectedRaw = expectedSHA256 {
                let expected = Downloader.normalizeDigest(expectedRaw)
                if !expected.isEmpty {
                    let actual = try SHA256.hex(ofFileAt: partial)
                    if actual != expected {
                        throw DecanterError.checksumMismatch(expected: expected, actual: actual)
                    }
                }
            }

            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: partial, to: destination)
        } catch {
            try? fm.removeItem(at: partial)
            if error is DecanterError || error is CancellationError {
                throw error
            }
            throw DecanterError.downloadFailed(error.localizedDescription)
        }
    }

    /// True for `https` URLs with a host and for local `file://` URLs.
    public static func isAllowed(_ url: URL) -> Bool {
        if url.isFileURL { return true }
        guard url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// Throws `DecanterError.downloadFailed("insecure URL …")` unless `isAllowed(url)`.
    static func checkAllowed(_ url: URL) throws {
        guard isAllowed(url) else {
            throw DecanterError.downloadFailed(
                "insecure URL \(url.absoluteString): Decanter only downloads over HTTPS")
        }
    }

    /// A redirect may only lead to another HTTPS URL (never to http:, file: or anything else).
    static func isAllowedRedirect(_ url: URL?) -> Bool {
        guard let target = url, !target.isFileURL else { return false }
        return isAllowed(target)
    }

    /// Lowercases, trims and strips an optional "sha256:" prefix.
    static func normalizeDigest(_ value: String) -> String {
        var digest = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if digest.hasPrefix("sha256:") {
            digest = String(digest.dropFirst("sha256:".count))
        }
        return digest
    }

    private func fetch(_ url: URL, to file: URL,
                       progress: (@Sendable (Double) -> Void)?) async throws {
        var request = URLRequest(url: url)
        request.setValue("Decanter", forHTTPHeaderField: "User-Agent")

        let delegate = StreamingDownloadDelegate(fileURL: file, sourceURL: url, progress: progress)
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let dedicated = URLSession(configuration: session.configuration,
                                   delegate: delegate,
                                   delegateQueue: queue)
        // By the time this runs the continuation has been resumed (completion, failure or
        // cancellation), so cancelling anything left is safe and lets the session (which
        // retains its delegate and queue) be released even if the task never started.
        defer { dedicated.invalidateAndCancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let task = dedicated.dataTask(with: request)
                delegate.start(task: task, continuation: continuation)
            }
        } onCancel: {
            delegate.cancel()
        }
    }
}

/// URLSession data delegate that appends each received chunk to a file.
final class StreamingDownloadDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let fileURL: URL
    private let sourceURL: URL
    private let progress: (@Sendable (Double) -> Void)?

    private var handle: FileHandle?
    private var continuation: CheckedContinuation<Void, Error>?
    private var task: URLSessionTask?
    private var failure: Error?
    private var cancelled = false
    private var received: Int64 = 0
    private var lastReported: Double = -1

    init(fileURL: URL, sourceURL: URL, progress: (@Sendable (Double) -> Void)?) {
        self.fileURL = fileURL
        self.sourceURL = sourceURL
        self.progress = progress
        super.init()
    }

    func start(task: URLSessionDataTask, continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        if cancelled {
            lock.unlock()
            task.cancel()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.task = task
        self.continuation = continuation
        lock.unlock()
        task.resume()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = task
        lock.unlock()
        running?.cancel()
    }

    private static func createFile(at url: URL) throws -> FileHandle {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
        guard fm.createFile(atPath: url.path, contents: nil) else {
            throw DecanterError.downloadFailed("Cannot create \(url.path)")
        }
        return try FileHandle(forWritingTo: url)
    }

    private func httpFailure(for response: URLResponse?) -> Error? {
        guard let http = response as? HTTPURLResponse else { return nil }
        if (200..<300).contains(http.statusCode) { return nil }
        return DecanterError.downloadFailed("HTTP \(http.statusCode) from \(sourceURL.absoluteString)")
    }

    /// Follows a redirect only when it stays on HTTPS; otherwise stops the download with
    /// "insecure redirect …" (passing nil to the completion handler stops the redirect).
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        if Downloader.isAllowedRedirect(request.url) {
            completionHandler(request)
            return
        }
        lock.lock()
        if failure == nil {
            let target = request.url?.absoluteString ?? "an unknown location"
            failure = DecanterError.downloadFailed(
                "insecure redirect from \(sourceURL.absoluteString) to \(target): "
                + "Decanter only downloads over HTTPS")
        }
        lock.unlock()
        completionHandler(nil)
        task.cancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var report: Double? = nil
        lock.lock()
        if failure == nil && !cancelled {
            if handle == nil {
                if let httpError = httpFailure(for: dataTask.response) {
                    failure = httpError
                } else {
                    do {
                        handle = try StreamingDownloadDelegate.createFile(at: fileURL)
                    } catch {
                        failure = error
                    }
                }
            }
            if failure == nil, let output = handle {
                do {
                    try output.write(contentsOf: data)
                    received += Int64(data.count)
                    let expected = dataTask.response?.expectedContentLength ?? -1
                    if expected > 0 {
                        let fraction = min(1.0, Double(received) / Double(expected))
                        if fraction > lastReported && (fraction - lastReported >= 0.005 || fraction >= 1.0) {
                            lastReported = fraction
                            report = fraction
                        }
                    }
                } catch {
                    failure = error
                }
            }
        }
        let shouldCancel = failure != nil
        lock.unlock()

        if shouldCancel {
            dataTask.cancel()
        }
        if let value = report, let callback = progress {
            callback(value)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let hadFile = handle != nil
        if let output = handle {
            try? output.close()
        }
        handle = nil

        var outcome: Error? = failure
        if outcome == nil && cancelled {
            outcome = CancellationError()
        }
        if outcome == nil, let transportError = error {
            outcome = DecanterError.downloadFailed(transportError.localizedDescription)
        }
        if outcome == nil, let httpError = httpFailure(for: task.response) {
            outcome = httpError
        }
        if outcome == nil && !hadFile {
            // Empty body: still produce an (empty) file.
            do {
                let empty = try StreamingDownloadDelegate.createFile(at: fileURL)
                try? empty.close()
            } catch {
                outcome = error
            }
        }
        let pending = continuation
        continuation = nil
        let sendFinalProgress = outcome == nil && lastReported < 1.0
        lock.unlock()

        if sendFinalProgress, let callback = progress {
            callback(1.0)
        }
        if let failureToReport = outcome {
            pending?.resume(throwing: failureToReport)
        } else {
            pending?.resume()
        }
    }
}
