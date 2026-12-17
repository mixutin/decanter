import Foundation

/// Runs child processes described by `ProcessSpec`.
public final class ProcessRunner: @unchecked Sendable {
    /// After the child exits, how long to keep waiting for EOF on its output pipe. Grandchildren
    /// (e.g. a daemonised `wineserver`) can inherit the pipe and keep it open long after the
    /// direct child is gone; we do not want to wait for them.
    static let drainGracePeriod: TimeInterval = 2
    /// Output kept in memory by `run` (the last bytes; earlier output is dropped).
    static let maximumCapturedOutput = 1 << 20
    /// Most bytes written to one log file; a program that prints without end cannot fill the disk.
    static let maximumLogSize: UInt64 = 32 << 20

    /// When true, `spawn` hands the child the log file's descriptor instead of a pipe. Needed
    /// by short-lived callers (the CLI exits right after starting a program; a pipe without a
    /// reader would kill the program with SIGPIPE). The log is then not size-limited.
    public let inheritsLogDescriptor: Bool

    public init(inheritsLogDescriptor: Bool = false) {
        self.inheritsLogDescriptor = inheritsLogDescriptor
    }

    /// Runs to completion; captures output; optionally tees output to `log`
    /// (appending to a file, creating it if needed). Does not throw on non-zero status.
    public func run(_ spec: ProcessSpec, log: URL? = nil) async throws -> ProcessResult {
        ProcessRunner.traceIfVerbose(spec)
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
    ///
    /// The child never gets a descriptor of the log file itself (it could write anything there,
    /// without limit, through a descriptor the sandbox no longer checks): it writes into a pipe
    /// that Decanter drains into the log, up to `maximumLogSize` bytes.
    @discardableResult
    public func spawn(_ spec: ProcessSpec, log: URL? = nil) throws -> Process {
        ProcessRunner.traceIfVerbose(spec)
        let process = ProcessRunner.makeProcess(spec)
        process.standardInput = FileHandle.nullDevice
        if let log = log, inheritsLogDescriptor {
            let handle = try ProcessRunner.openLog(log)
            process.standardOutput = handle
            process.standardError = handle
            defer { try? handle.close() } // the child has its own copy
            try process.run()
        } else if let log = log {
            let handle = try ProcessRunner.openLog(log)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            let collector = ProcessOutputCollector(log: handle, keepOutput: false)
            let readHandle = pipe.fileHandleForReading
            do {
                try process.run()
            } catch {
                _ = collector.finish()
                throw error
            }
            // Drained without blocking a thread: grandchildren (wineserver) may keep the pipe open.
            readHandle.readabilityHandler = { fileHandle in
                let chunk = fileHandle.availableData
                if chunk.isEmpty {
                    fileHandle.readabilityHandler = nil
                    _ = collector.finish()
                } else {
                    collector.append(chunk)
                }
            }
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

/// Thread-safe accumulator for a child's output, optionally teeing to a log file. Keeps only the
/// last `ProcessRunner.maximumCapturedOutput` bytes in memory and writes at most
/// `ProcessRunner.maximumLogSize` bytes to the log.
final class ProcessOutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var log: FileHandle?
    private var logged: UInt64 = 0
    private let keepOutput: Bool
    private var finished = false
    private var result: String = ""

    init(log: FileHandle?, keepOutput: Bool = true) {
        self.log = log
        self.keepOutput = keepOutput
    }

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return }
        if keepOutput {
            buffer.append(data)
            let limit = ProcessRunner.maximumCapturedOutput
            if buffer.count > limit {
                buffer = Data(buffer.suffix(limit))
            }
        }
        // The throwing API: the legacy write(_:) raises an uncatchable exception on I/O errors.
        // A failed log write (disk full, volume removed) must not take the process down.
        if let handle = log {
            let room = ProcessRunner.maximumLogSize > logged ? ProcessRunner.maximumLogSize - logged : 0
            let slice = data.prefix(Int(min(UInt64(data.count), room)))
            do {
                if !slice.isEmpty {
                    try handle.write(contentsOf: slice)
                    logged += UInt64(slice.count)
                }
                if UInt64(data.count) > room {
                    try handle.write(contentsOf: Data("\n[Decanter: log limit reached; further output dropped]\n".utf8))
                    try? handle.close()
                    log = nil
                }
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
            buffer = Data()
            try? log?.close()
            log = nil
        }
        return result
    }

}

extension ProcessRunner {
    /// With DECANTER_VERBOSE=1, prints each command and its Wine-related environment to stderr,
    /// for troubleshooting. Never prints other variables (they may hold secrets).
    static func traceIfVerbose(_ spec: ProcessSpec,
                               environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard environment["DECANTER_VERBOSE"] == "1" else { return }
        FileHandle.standardError.write(Data(verboseTrace(spec).utf8))
    }

    static func verboseTrace(_ spec: ProcessSpec) -> String {
        let shown = spec.environment
            .filter { key, _ in
                key == "PATH" || key == "HOME" || key == "TMPDIR"
                    || ["WINE", "DYLD_", "MTL_", "DXVK_", "W_", "XDG_"].contains { key.hasPrefix($0) }
            }
            .sorted { $0.key < $1.key }
            .map { "    \($0.key)=\($0.value)" }
        var lines = ["+ \(spec.commandLine)"]
        if let dir = spec.currentDirectory { lines.append("    (cwd \(dir.path))") }
        lines += shown
        lines.append("    (\(spec.environment.count) environment variables in total)")
        return lines.joined(separator: "\n") + "\n"
    }
}
