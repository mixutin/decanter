import Foundation

/// Runs child processes described by `ProcessSpec`.
public final class ProcessRunner: @unchecked Sendable {
    /// After the child exits, how long to keep waiting for EOF on its output pipe. Grandchildren
    /// (e.g. a daemonised `wineserver`) can inherit the pipe and keep it open long after the
    /// direct child is gone; we do not want to wait for them.
    static let drainGracePeriod: TimeInterval = 2

    public init() {}

    /// Runs to completion; captures output; optionally tees output to `log`
    /// (appending to a file, creating it if needed). Does not throw on non-zero status.
    public func run(_ spec: ProcessSpec, log: URL? = nil) async throws -> ProcessResult {
        let process = ProcessRunner.makeProcess(spec)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice

        var logHandle: FileHandle? = nil
        if let log = log {
            logHandle = try ProcessRunner.openLog(log)
        }
        let collector = ProcessOutputCollector(log: logHandle)
        let readHandle = pipe.fileHandleForReading

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ProcessResult, Error>) in
            let exited = DispatchSemaphore(value: 0)
            let drained = DispatchSemaphore(value: 0)

            // Must be set before run().
            process.terminationHandler = { _ in
                _ = exited.signal()
            }

            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                _ = collector.finish()
                continuation.resume(throwing: error)
                return
            }

            // Read on a background thread so a full pipe buffer can never block the child.
            DispatchQueue.global(qos: .utility).async {
                while true {
                    let chunk = readHandle.availableData
                    if chunk.isEmpty { break }
                    collector.append(chunk)
                }
                drained.signal()
            }

            DispatchQueue.global(qos: .utility).async {
                exited.wait()
                _ = drained.wait(timeout: .now() + ProcessRunner.drainGracePeriod)
                let output = collector.finish()
                continuation.resume(returning: ProcessResult(status: process.terminationStatus, output: output))
            }
        }
    }

    /// Starts without waiting; stdout/stderr go to `log` (or /dev/null). Returns the Process.
    @discardableResult
    public func spawn(_ spec: ProcessSpec, log: URL? = nil) throws -> Process {
        let process = ProcessRunner.makeProcess(spec)
        process.standardInput = FileHandle.nullDevice
        if let log = log {
            let handle = try ProcessRunner.openLog(log)
            process.standardOutput = handle
            process.standardError = handle
            do {
                try process.run()
            } catch {
                try? handle.close()
                throw error
            }
            // The child has its own copy of the descriptor.
            try? handle.close()
        } else {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }
        return process
    }

    // MARK: - Helpers

    static func makeProcess(_ spec: ProcessSpec) -> Process {
        let process = Process()
        process.executableURL = spec.executable
        process.arguments = spec.arguments
        if !spec.environment.isEmpty {
            process.environment = spec.environment
        }
        if let dir = spec.currentDirectory {
            process.currentDirectoryURL = dir
        }
        return process
    }

    /// Opens `url` for appending, creating the file and its directory when needed.
    static func openLog(_ url: URL) throws -> FileHandle {
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: url.path) {
            _ = fm.createFile(atPath: url.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: url)
        do {
            _ = try handle.seekToEnd()
        } catch {
            try? handle.close()
            throw error
        }
        return handle
    }
}

/// Thread-safe accumulator for a child's output, optionally teeing to a log file.
final class ProcessOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var log: FileHandle?
    private var finished = false
    private var result: String = ""

    init(log: FileHandle?) {
        self.log = log
    }

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        buffer.append(data)
        // The throwing API: the legacy write(_:) raises an uncatchable exception on I/O errors.
        // A failed log write (disk full, volume removed) must not take the process down.
        if let handle = log {
            do {
                try handle.write(contentsOf: data)
            } catch {
                try? handle.close()
                log = nil
            }
        }
    }

    /// Stops collecting, closes the log and returns the output (idempotent).
    func finish() -> String {
        lock.lock()
        defer { lock.unlock() }
        if !finished {
            finished = true
            result = String(decoding: buffer, as: UTF8.self)
            try? log?.close()
            log = nil
        }
        return result
    }
}
