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
        // otherwise refuse to load the unsigned Wine libraries. Failure is not fatal.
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

    static func extract(archive: URL, into directory: URL) async throws {
        let command = tarCommand()
        let arguments = command.arguments + ["-xf", archive.path, "-C", directory.path]
        let result = try await runTool(command.executable, arguments)
        if result.status != 0 {
            throw DecanterError.processFailed(command: "tar -xf \(archive.lastPathComponent)",
                                              status: result.status, output: result.output)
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
    static func runTool(_ executable: URL, _ arguments: [String]) async throws -> (status: Int32, output: String) {
        let fm = FileManager.default
        let logURL = fm.temporaryDirectory.appendingPathComponent("decanter-tool-\(UUID().uuidString).log")
        guard fm.createFile(atPath: logURL.path, contents: nil) else {
            throw DecanterError.unsupported("Cannot create a temporary file in \(fm.temporaryDirectory.path).")
        }
        defer { try? fm.removeItem(at: logURL) }
        let logHandle = try FileHandle(forWritingTo: logURL)

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = logHandle
        process.standardError = logHandle
        process.standardInput = FileHandle.nullDevice

        let status: Int32
        do {
            status = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                process.terminationHandler = { finished in
                    continuation.resume(returning: finished.terminationStatus)
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } catch {
            try? logHandle.close()
            throw error
        }
        try? logHandle.close()

        let data = (try? Data(contentsOf: logURL)) ?? Data()
        let output = String(decoding: data, as: UTF8.self)
        return (status: status, output: output)
    }
}
