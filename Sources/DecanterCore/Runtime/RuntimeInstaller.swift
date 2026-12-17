import Foundation

/// Downloads, extracts and removes Decanter-managed Wine runtimes.
///
/// Layout: `<runtimesRoot>/<release.id>/` holds the extracted archive plus `runtime.json`
/// (a `WineRuntime` encoded as JSON) which `RuntimeDiscovery` reads back.
public struct RuntimeInstaller: Sendable {
    public let paths: DecanterPaths
    public let downloader: Downloader

    public init(paths: DecanterPaths = .default, downloader: Downloader = Downloader()) {
        self.paths = paths
        self.downloader = downloader
    }

    /// Downloads the tarball, extracts it into `runtimesRoot/<release.id>/`, writes `runtime.json`,
    /// removes the quarantine attribute on macOS and returns the runtime.
    /// Progress: 0...0.9 while downloading, 1.0 when done.
    ///
    /// A release without a published SHA-256 cannot be verified and is refused with
    /// `.unsupported` unless `allowUnverified` is true (an explicit, warned-about user choice).
    public func install(_ release: RuntimeRelease, allowUnverified: Bool = false,
                        progress: (@Sendable (Double) -> Void)? = nil) async throws -> WineRuntime {
        let fm = FileManager.default
        guard RuntimeInstaller.isSafeDirectoryName(release.id) else {
            throw DecanterError.invalidFile("Unsafe runtime id “\(release.id)”.")
        }
        if !allowUnverified && !RuntimeInstaller.isVerifiable(release) {
            throw DecanterError.unsupported(
                "\(release.name) has no published SHA-256 checksum, so Decanter cannot verify the download. "
                + "Choose a build with a checksum, or install it anyway with "
                + "`decanter runtimes install \(release.id) --allow-unverified` if you trust the source.")
        }
        try paths.ensureDirectories()

        var fileName = release.downloadURL.lastPathComponent
        if fileName.isEmpty || fileName == "/" {
            fileName = "\(release.id).tar.xz"
        }
        let archive = paths.downloadsRoot.appendingPathComponent(fileName)

        var downloadProgress: (@Sendable (Double) -> Void)? = nil
        if let report = progress {
            downloadProgress = { (value: Double) in report(value * 0.9) }
        }
        try await downloader.download(from: release.downloadURL, to: archive,
                                      expectedSHA256: release.sha256, progress: downloadProgress)
        defer { try? fm.removeItem(at: archive) }

        let destination = paths.runtimesRoot.appendingPathComponent(release.id, isDirectory: true)
        let staging = paths.runtimesRoot.appendingPathComponent(
            ".staging-\(release.id)-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try await RuntimeInstaller.extract(archive: archive, into: staging)
            guard RuntimeInstaller.findWineRoot(in: staging) != nil else {
                throw DecanterError.invalidFile(
                    "The downloaded archive does not contain a Wine installation (bin/wine).")
            }
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: staging, to: destination)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }

        guard let wineRoot = RuntimeInstaller.findWineRoot(in: destination) else {
            throw DecanterError.invalidFile("No bin/wine found in \(destination.path).")
        }
        let runtime = WineRuntime(id: "managed:\(release.id)",
                                  name: release.name,
                                  version: release.version,
                                  kind: .managed,
                                  root: wineRoot,
                                  supportsD3DMetal: RuntimeDiscovery.hasD3DMetal(wineRoot))
        try RuntimeInstaller.writeManifest(runtime, in: destination)

        #if os(macOS)
        // Builds downloaded from the internet carry com.apple.quarantine; Gatekeeper would
        // otherwise refuse to load the unsigned Wine libraries. Done only here: for the
        // installed runtime directory, after the download was verified and the extracted tree
        // passed `validateExtractedTree`. Failure is not fatal.
        _ = try? await RuntimeInstaller.runTool(URL(fileURLWithPath: "/usr/bin/xattr"),
                                                ["-dr", "com.apple.quarantine", destination.path])
        #endif

        progress?(1.0)
        return runtime
    }

    /// Deletes a managed runtime's directory. Throws .unsupported for non-managed runtimes.
    public func uninstall(_ runtime: WineRuntime) throws {
        guard runtime.kind == .managed else {
            throw DecanterError.unsupported(
                "“\(runtime.name)” was not installed by Decanter and cannot be uninstalled here.")
        }
        guard let directory = managedDirectory(for: runtime) else {
            throw DecanterError.runtimeNotFound(runtime.id)
        }
        try FileManager.default.removeItem(at: directory)
    }

    /// First directory under `dir` (breadth-first, max depth 6, `dir` itself included) that
    /// contains bin/wine or bin/wine64 as an executable regular file. Symlinked directories
    /// are not followed.
    public static func findWineRoot(in dir: URL) -> URL? {
        let fm = FileManager.default
        var queue: [(url: URL, depth: Int)] = [(url: dir.standardizedFileURL, depth: 0)]
        var index = 0
        while index < queue.count {
            let current = queue[index]
            index += 1
            if RuntimeDiscovery.hasWineBinary(current.url) {
                return current.url
            }
            if current.depth >= 6 { continue }
            guard let names = try? fm.contentsOfDirectory(atPath: current.url.path) else { continue }
            for name in names.sorted() {
                let child = current.url.appendingPathComponent(name, isDirectory: true)
                // attributesOfItem uses lstat, so a symlink reports .typeSymbolicLink and is skipped.
                guard let attributes = try? fm.attributesOfItem(atPath: child.path),
                      let fileType = attributes[.type] as? FileAttributeType,
                      fileType == .typeDirectory else { continue }
                queue.append((url: child, depth: current.depth + 1))
            }
        }
        return nil
    }

    // MARK: - Helpers

    /// The top-level directory under runtimesRoot that holds this managed runtime.
    func managedDirectory(for runtime: WineRuntime) -> URL? {
        let fm = FileManager.default
        let base = paths.runtimesRoot.standardizedFileURL.resolvingSymlinksInPath()
        let basePath = base.path
        let runtimePath = runtime.root.standardizedFileURL.resolvingSymlinksInPath().path
        if runtimePath.hasPrefix(basePath + "/") {
            let remainder = runtimePath.dropFirst(basePath.count + 1)
            if let first = remainder.split(separator: "/").first {
                let name = String(first)
                if RuntimeInstaller.isSafeDirectoryName(name) {
                    let directory = base.appendingPathComponent(name, isDirectory: true)
                    if fm.fileExists(atPath: directory.path) { return directory }
                }
            }
        }
        let idPrefix = "managed:"
        if runtime.id.hasPrefix(idPrefix) {
            let name = String(runtime.id.dropFirst(idPrefix.count))
            if RuntimeInstaller.isSafeDirectoryName(name) {
                let directory = paths.runtimesRoot.appendingPathComponent(name, isDirectory: true)
                if fm.fileExists(atPath: directory.path) { return directory }
            }
        }
        return nil
    }

    /// True when the release carries a non-empty SHA-256 to check the download against.
    public static func isVerifiable(_ release: RuntimeRelease) -> Bool {
        guard let digest = release.sha256 else { return false }
        return !Downloader.normalizeDigest(digest).isEmpty
    }

    static func isSafeDirectoryName(_ name: String) -> Bool {
        if name.isEmpty || name == "." || name == ".." { return false }
        if name.hasPrefix(".") { return false }
        if name.contains("/") || name.contains("\\") || name.contains(":") { return false }
        return true
    }

    /// Writes `<directory>/runtime.json` (pretty-printed, sorted keys).
    static func writeManifest(_ runtime: WineRuntime, in directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(runtime)
        try data.write(to: directory.appendingPathComponent("runtime.json"), options: .atomic)
    }

    /// Lists the archive, refuses unsafe entry names, extracts it into `directory` and then
    /// checks the extracted tree (`validateExtractedTree`). Throws `.invalidFile` for an unsafe
    /// archive; the caller deletes `directory` on any error.
    static func extract(archive: URL, into directory: URL) async throws {
        let command = tarCommand()

        // 1. List first: no absolute paths, no ".." components.
        // GNU tar strips leading "/" and "../" from names even when listing; -P makes it print
        // them verbatim so they can be refused here. (bsdtar on macOS lists names verbatim.)
        var listArguments = command.arguments + ["-tf", archive.path]
        #if !os(macOS)
        listArguments.insert("-P", at: command.arguments.count)
        #endif
        let listing = try await runTool(command.executable, listArguments, separateStderr: true)
        if listing.status != 0 {
            throw DecanterError.processFailed(command: "tar -tf \(archive.lastPathComponent)",
                                              status: listing.status, output: listing.output)
        }
        let entries = listing.output.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        if let bad = entries.first(where: { !isSafeArchiveEntry($0) }) {
            throw DecanterError.invalidFile(
                "The archive contains an unsafe path (“\(bad)”); it was not extracted.")
        }

        // 2. Extract. Never restore the archive's owner (GNU tar would as root); bsdtar on
        //    macOS does not restore ownership for a normal user anyway.
        var arguments = command.arguments + ["-xf", archive.path, "-C", directory.path]
        #if !os(macOS)
        arguments.insert("--no-same-owner", at: command.arguments.count)
        #endif
        let result = try await runTool(command.executable, arguments)
        if result.status != 0 {
            throw DecanterError.processFailed(command: "tar -xf \(archive.lastPathComponent)",
                                              status: result.status, output: result.output)
        }

        // 3. Nothing extracted may point outside the extraction folder.
        try validateExtractedTree(directory)
    }

    /// A tar member name is safe when it is relative and has no ".." component.
    static func isSafeArchiveEntry(_ name: String) -> Bool {
        if name.isEmpty { return true }
        if name.hasPrefix("/") || name.hasPrefix("\\") { return false }
        if name.contains("\0") { return false }
        let components = name.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "/" || $0 == "\\" })
        return !components.contains("..")
    }

    /// Walks the extracted tree without following symlinks. Throws `.invalidFile` when a
    /// symlink resolves to a location outside `root` (absolute or via ".."), or when an entry
    /// is something other than a file, directory or symlink. Clears setuid/setgid bits.
    static func validateExtractedTree(_ root: URL) throws {
        let fm = FileManager.default
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        var stack: [URL] = [base]
        while let directory = stack.popLast() {
            let names: [String]
            do {
                names = try fm.contentsOfDirectory(atPath: directory.path)
            } catch {
                throw DecanterError.invalidFile("Cannot read the extracted runtime: \(error.localizedDescription)")
            }
            for name in names {
                let item = directory.appendingPathComponent(name)
                // attributesOfItem uses lstat: symlinks are reported as symlinks, not followed.
                let attributes = try fm.attributesOfItem(atPath: item.path)
                let type = attributes[.type] as? FileAttributeType
                switch type {
                case .typeDirectory?:
                    stack.append(item)
                    try clearSpecialModeBits(item, attributes: attributes)
                case .typeRegular?:
                    try clearSpecialModeBits(item, attributes: attributes)
                case .typeSymbolicLink?:
                    let target = try fm.destinationOfSymbolicLink(atPath: item.path)
                    guard symlinkStaysInside(link: item, target: target, root: base) else {
                        throw DecanterError.invalidFile(
                            "The archive contains a link that points outside the runtime "
                            + "(“\(name)” → “\(target)”); it was not installed.")
                    }
                default:
                    throw DecanterError.invalidFile(
                        "The archive contains an unexpected special file (“\(name)”); it was not installed.")
                }
            }
        }
    }

    /// True when the symlink at `link` with contents `target` resolves inside `root`
    /// (component-wise compare of fully resolved paths; `root` must already be resolved).
    static func symlinkStaysInside(link: URL, target: String, root: URL) -> Bool {
        if target.isEmpty || target.hasPrefix("/") { return false }
        let lexical = link.deletingLastPathComponent().appendingPathComponent(target).standardizedFileURL
        // Lexical check first (catches dangling "../../x"), then the resolved one (catches
        // chains through other links).
        guard isInside(lexical.path, root: root.path) else { return false }
        let resolved = lexical.resolvingSymlinksInPath().standardizedFileURL
        return isInside(resolved.path, root: root.path)
    }

    static func isInside(_ path: String, root: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        let rootParts = root.split(separator: "/", omittingEmptySubsequences: true)
        if parts.contains("..") { return false }
        guard parts.count >= rootParts.count else { return false }
        return Array(parts.prefix(rootParts.count)) == rootParts
    }

    private static func clearSpecialModeBits(_ url: URL, attributes: [FileAttributeKey: Any]) throws {
        guard let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value else { return }
        let special: UInt16 = 0o6000 // setuid | setgid
        if mode & special != 0 {
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode & ~special)],
                                                  ofItemAtPath: url.path)
        }
    }

    /// `/usr/bin/tar` on macOS; on Linux the first tar found, else `env tar`.
    static func tarCommand() -> (executable: URL, arguments: [String]) {
        #if os(macOS)
        return (executable: URL(fileURLWithPath: "/usr/bin/tar"), arguments: [])
        #else
        for candidate in ["/usr/bin/tar", "/bin/tar", "/usr/local/bin/tar"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return (executable: URL(fileURLWithPath: candidate), arguments: [])
            }
        }
        return (executable: URL(fileURLWithPath: "/usr/bin/env"), arguments: ["tar"])
        #endif
    }

    /// Runs a tool to completion without blocking a thread; stdout+stderr are captured
    /// through a temporary file (no pipe-buffer deadlocks).
    /// With `separateStderr`, `output` holds stdout only (stderr is discarded), e.g. for
    /// parsing `tar -tf` without warnings mixed in.
    static func runTool(_ executable: URL, _ arguments: [String],
                        separateStderr: Bool = false) async throws -> (status: Int32, output: String) {
        // Output goes through a pipe, never a file in the temporary folder: sandboxed bottles can
        // write there, and could swap such a file for a link (the unsandboxed tool would then
        // write through it) or replace the archive listing before it is checked.
        let pipe = Pipe()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = separateStderr ? FileHandle.nullDevice : pipe
        process.standardInput = FileHandle.nullDevice
        let readHandle = pipe.fileHandleForReading
        let collected = ToolOutput()

        let status: Int32 = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
            let exited = DispatchSemaphore(value: 0)
            let drained = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in exited.signal() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
                return
            }
            DispatchQueue.global(qos: .utility).async {
                while true {
                    let chunk = readHandle.availableData
                    if chunk.isEmpty { break }
                    collected.append(chunk)
                }
                drained.signal()
            }
            DispatchQueue.global(qos: .utility).async {
                exited.wait()
                drained.wait()
                continuation.resume(returning: process.terminationStatus)
            }
        }
        guard !collected.overflowed else {
            throw DecanterError.invalidFile("\(executable.lastPathComponent) printed more output than Decanter accepts")
        }
        return (status: status, output: String(decoding: collected.data, as: UTF8.self))
    }
}

/// Output of a helper tool (tar, xattr), complete — an archive listing must never be cut — but
/// bounded so a hostile archive cannot exhaust memory.
final class ToolOutput: @unchecked Sendable {
    static let limit = 256 << 20
    private let lock = NSLock()
    private var buffer = Data()
    private(set) var overflowed = false

    func append(_ chunk: Data) {
        lock.lock()
        defer { lock.unlock() }
        if buffer.count + chunk.count > ToolOutput.limit {
            overflowed = true
        } else {
            buffer.append(chunk)
        }
    }

    var data: Data {
        lock.lock()
        defer { lock.unlock() }
        return buffer
    }
}

