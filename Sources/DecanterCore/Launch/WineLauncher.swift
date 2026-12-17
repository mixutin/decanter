import Foundation

/// Built-in Wine tools.
public enum WineTool: String, CaseIterable, Sendable {
    case winecfg, regedit, taskmgr, control, cmd, explorer, uninstaller, notepad

    public var displayName: String {
        switch self {
        case .winecfg: return "Wine Configuration"
        case .regedit: return "Registry Editor"
        case .taskmgr: return "Task Manager"
        case .control: return "Control Panel"
        case .cmd: return "Command Prompt"
        case .explorer: return "File Explorer"
        case .uninstaller: return "Uninstall Programs"
        case .notepad: return "Notepad"
        }
    }

    public var wineArguments: [String] {
        switch self {
        case .cmd: return ["start", "cmd"]
        default: return [rawValue]
        }
    }
}

/// Starts Wine processes inside bottles.
public final class WineLauncher: @unchecked Sendable {
    public let store: BottleStore
    public let discovery: RuntimeDiscovery
    public let runner: ProcessRunner

    public init(store: BottleStore, discovery: RuntimeDiscovery = RuntimeDiscovery(),
                runner: ProcessRunner = ProcessRunner()) {
        self.store = store
        self.discovery = discovery
        self.runner = runner
    }

    // MARK: - Runtime and specs

    /// bottle.runtimeID → discovery.runtime(id:), else discovery.defaultRuntime().
    public func runtime(for bottle: Bottle) throws -> WineRuntime {
        if let id = bottle.runtimeID, !id.isEmpty {
            if let runtime = discovery.runtime(id: id) {
                return runtime
            }
            throw DecanterError.runtimeNotFound(id)
        }
        if let runtime = discovery.defaultRuntime() {
            return runtime
        }
        throw DecanterError.noRuntimeInstalled
    }

    /// Spec for `wine <args>` in this bottle (pure apart from runtime lookup and the host check
    /// in `checkHostCanRun`).
    public func spec(bottle: Bottle, wineArguments: [String], extraEnvironment: [String: String] = [:],
                     currentDirectory: URL? = nil) throws -> ProcessSpec {
        let runtime = try self.runtime(for: bottle)
        try WineLauncher.checkHostCanRun(runtime)
        let env = WineEnvironment.make(bottle: bottle, runtime: runtime,
                                       base: ProcessInfo.processInfo.environment,
                                       extra: extraEnvironment)
        return ProcessSpec(executable: runtime.wineBinary, arguments: wineArguments,
                           environment: env, currentDirectory: currentDirectory)
    }

    /// Spec for `wineserver <args>` in this bottle.
    public func wineserverSpec(bottle: Bottle, arguments: [String]) throws -> ProcessSpec {
        let runtime = try self.runtime(for: bottle)
        try WineLauncher.checkHostCanRun(runtime)
        let env = WineEnvironment.make(bottle: bottle, runtime: runtime,
                                       base: ProcessInfo.processInfo.environment)
        return ProcessSpec(executable: runtime.wineserverBinary, arguments: arguments, environment: env)
    }

    // MARK: - Prefix management

    /// `wineboot --init`, then applies RegistryCommand.commands(for:). Waits. Logs to logFile(…).
    public func initializePrefix(_ bottle: Bottle) async throws {
        guard bottle.settings.arch.isSupportedOnThisHost else {
            throw DecanterError.unsupported(PrefixArch.win32UnsupportedMessage)
        }
        try FileManager.default.createDirectory(at: bottle.prefixURL, withIntermediateDirectories: true)
        let log = logFile(for: bottle, label: "init")
        let boot = try spec(bottle: bottle, wineArguments: ["wineboot", "--init"])
        let result = try await runner.run(boot, log: log)
        guard result.status == 0 else {
            throw DecanterError.processFailed(command: boot.commandLine, status: result.status,
                                              output: result.output)
        }
        // Let wineserver flush the new registry to disk before we edit it.
        try? await waitForWineserver(bottle, log: log)
        try await applyRegistry(bottle, log: log)
        // Fresh prefix, nothing else running: wait so system.reg exists (isInitialized) afterwards.
        try? await waitForWineserver(bottle, log: log)
    }

    /// Re-applies registry settings after a settings change. Initialises the prefix first if
    /// it does not exist yet.
    public func applySettings(_ bottle: Bottle) async throws {
        if !bottle.isInitialized {
            try await initializePrefix(bottle)
            return
        }
        try await applyRegistry(bottle, log: logFile(for: bottle, label: "settings"))
    }

    private func applyRegistry(_ bottle: Bottle, log: URL) async throws {
        for arguments in RegistryCommand.commands(for: bottle.settings) {
            let regSpec = try spec(bottle: bottle, wineArguments: arguments)
            let result = try await runner.run(regSpec, log: log)
            guard result.status == 0 else {
                throw DecanterError.processFailed(command: regSpec.commandLine, status: result.status,
                                                  output: result.output)
            }
        }
    }

    /// `wineserver -w`: waits until the bottle's wineserver has exited (registry saved).
    private func waitForWineserver(_ bottle: Bottle, log: URL?) async throws {
        let waitSpec = try wineserverSpec(bottle: bottle, arguments: ["-w"])
        _ = try await runner.run(waitSpec, log: log)
    }

    // MARK: - Launching

    /// Launches a program without waiting.
    @discardableResult
    public func launch(bottle: Bottle, program: String, arguments: [String] = [],
                       environment: [String: String] = [:]) async throws -> Process {
        let programSpec = try await prepareProgram(bottle: bottle, program: program,
                                                   arguments: arguments, environment: environment)
        return try runner.spawn(programSpec.spec, log: programSpec.log)
    }

    /// Like launch but waits and returns the result.
    public func runAndWait(bottle: Bottle, program: String, arguments: [String] = [],
                           environment: [String: String] = [:]) async throws -> ProcessResult {
        let programSpec = try await prepareProgram(bottle: bottle, program: program,
                                                   arguments: arguments, environment: environment)
        return try await runner.run(programSpec.spec, log: programSpec.log)
    }

    /// Built-in Wine tools. Spawns without waiting.
    @discardableResult
    public func openTool(_ tool: WineTool, in bottle: Bottle) async throws -> Process {
        if !bottle.isInitialized {
            try await initializePrefix(bottle)
        }
        let toolSpec = try spec(bottle: bottle, wineArguments: tool.wineArguments)
        return try runner.spawn(toolSpec, log: logFile(for: bottle, label: tool.rawValue))
    }

    /// `wineserver -k` for the bottle (waits). A non-zero status (e.g. no server running) is ignored.
    public func killAll(in bottle: Bottle) async throws {
        let killSpec = try wineserverSpec(bottle: bottle, arguments: ["-k"])
        _ = try await runner.run(killSpec, log: nil)
    }

    /// <logsRoot>/<bottle dir name>-<yyyyMMdd-HHmmss>.log
    public func logFile(for bottle: Bottle, label: String) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        return store.paths.logsRoot.appendingPathComponent("\(bottle.url.lastPathComponent)-\(stamp).log")
    }

    // MARK: - Host checks

    /// Where macOS keeps Rosetta 2 once it is installed.
    static let rosettaRuntimePath = "/Library/Apple/usr/libexec/oah/libRosettaRuntime"

    /// True on an Apple Silicon Mac without Rosetta 2. The Wine builds Decanter installs or
    /// finds are x86_64 only, so nothing can run there until Rosetta is installed.
    public static var isRosettaMissing: Bool {
        #if os(macOS) && arch(arm64)
        return !FileManager.default.fileExists(atPath: rosettaRuntimePath)
        #else
        return false
        #endif
    }

    public static let rosettaRequiredMessage =
        "Rosetta 2 is required to run Wine on this Mac. Install it in Terminal with: "
        + "softwareupdate --install-rosetta --agree-to-license"

    /// Throws `.unsupported` with install instructions when Rosetta 2 is missing and the
    /// runtime's wine binary has no native arm64 code (instead of the cryptic
    /// "Bad CPU type in executable" from Process.run).
    public static func checkHostCanRun(_ runtime: WineRuntime) throws {
        guard isRosettaMissing else { return }
        if machOContainsARM64(at: runtime.wineBinary) { return }
        throw DecanterError.unsupported(rosettaRequiredMessage)
    }

    /// True when the file is a thin arm64 Mach-O or a universal binary with an arm64 slice.
    static func machOContainsARM64(at url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4096) else { return false }
        return machOContainsARM64(Array(data))
    }

    /// Pure variant of `machOContainsARM64(at:)` working on the file's first bytes.
    static func machOContainsARM64(_ bytes: [UInt8]) -> Bool {
        let cpuTypeARM64: UInt32 = 0x0100_000C
        func word(_ offset: Int, bigEndian: Bool) -> UInt32? {
            guard offset >= 0, offset + 4 <= bytes.count else { return nil }
            var value: UInt32 = 0
            for i in 0..<4 {
                let byte = UInt32(bytes[bigEndian ? offset + i : offset + 3 - i])
                value = (value << 8) | byte
            }
            return value
        }
        guard let magic = word(0, bigEndian: true) else { return false }
        switch magic {
        case 0xCFFA_EDFE: // MH_MAGIC_64 stored little-endian (thin 64-bit Mach-O)
            return word(4, bigEndian: false) == cpuTypeARM64
        case 0xCAFE_BABE, 0xCAFE_BABF: // FAT_MAGIC / FAT_MAGIC_64 (big-endian headers)
            guard let count = word(4, bigEndian: true), count > 0, count <= 32 else { return false }
            let entrySize = magic == 0xCAFE_BABE ? 20 : 32
            for index in 0..<Int(count) {
                if word(8 + index * entrySize, bigEndian: true) == cpuTypeARM64 { return true }
            }
            return false
        default:
            return false
        }
    }

    // MARK: - Program helpers

    /// Wine arguments for running the file at `hostURL` (by extension, case-insensitive).
    /// .msi and .bat/.cmd are passed as Windows paths (via PathMapper) because msiexec and cmd
    /// treat a leading "/" as a switch; .exe and .lnk get the host path. A file outside drive_c
    /// is reached through drive Z:, so callers must stage it first when Z: is gone
    /// (see `stagedProgramURL`).
    public static func wineArguments(forProgramAt hostURL: URL, arguments: [String], prefix: URL) -> [String] {
        let hostPath = hostURL.path
        switch hostURL.pathExtension.lowercased() {
        case "msi":
            let windowsPath = PathMapper(prefix: prefix).windowsPath(forHostURL: hostURL)
            return ["msiexec", "/i", windowsPath] + arguments
        case "bat", "cmd":
            let windowsPath = PathMapper(prefix: prefix).windowsPath(forHostURL: hostURL)
            return ["cmd", "/c", windowsPath] + arguments
        case "lnk":
            return ["start", "/unix", hostPath] + arguments
        default:
            return [hostPath] + arguments
        }
    }

    /// True for "C:..." style input (letter followed by a colon).
    static func looksLikeWindowsPath(_ s: String) -> Bool {
        let scalars = Array(s.unicodeScalars)
        guard scalars.count >= 2, scalars[1] == ":" else { return false }
        let c = scalars[0]
        return (c >= "A" && c <= "Z") || (c >= "a" && c <= "z")
    }

    /// Resolves a host or Windows path to an existing host file. Throws .programNotFound.
    func resolveProgram(_ program: String, in bottle: Bottle) throws -> URL {
        let url: URL
        if WineLauncher.looksLikeWindowsPath(program) {
            guard let mapped = PathMapper(prefix: bottle.prefixURL).hostURL(forWindowsPath: program) else {
                throw DecanterError.programNotFound(program)
            }
            url = mapped
        } else {
            let expanded = NSString(string: program).expandingTildeInPath
            url = URL(fileURLWithPath: expanded)
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw DecanterError.programNotFound(program)
        }
        return url
    }

    private struct PreparedProgram {
        var spec: ProcessSpec
        var log: URL
    }

    /// Folder (inside drive_c) that files from outside an isolated bottle are copied into.
    public static func stagingFolder(for bottle: Bottle) -> URL {
        bottle.driveC.appendingPathComponent("users/Public/Downloads/Decanter", isDirectory: true)
    }

    /// `hostURL` itself when Wine can see it in this bottle (it is inside drive_c, or drive Z:
    /// still maps the Mac disk). Otherwise — a bottle isolated from Mac files — the file is
    /// copied into `stagingFolder(for:)` (replacing an earlier copy) and the copy is returned.
    public static func stagedProgramURL(_ hostURL: URL, in bottle: Bottle) throws -> URL {
        let mapper = PathMapper(prefix: bottle.prefixURL)
        if mapper.isInsideDriveC(hostURL) || mapper.driveRoot(letter: "z") != nil {
            return hostURL
        }
        let fm = FileManager.default
        let folder = stagingFolder(for: bottle)
        let copy = folder.appendingPathComponent(hostURL.lastPathComponent)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        if (try? fm.attributesOfItem(atPath: copy.path)) != nil {
            try fm.removeItem(at: copy)
        }
        try fm.copyItem(at: hostURL.resolvingSymlinksInPath(), to: copy)
        return copy
    }

    private func prepareProgram(bottle: Bottle, program: String, arguments: [String],
                                environment: [String: String]) async throws -> PreparedProgram {
        if !bottle.isInitialized {
            try await initializePrefix(bottle)
        }
        let hostURL = try WineLauncher.stagedProgramURL(resolveProgram(program, in: bottle), in: bottle)
        let wineArgs = WineLauncher.wineArguments(forProgramAt: hostURL, arguments: arguments,
                                                  prefix: bottle.prefixURL)
        let programSpec = try spec(bottle: bottle, wineArguments: wineArgs,
                                   extraEnvironment: environment,
                                   currentDirectory: hostURL.deletingLastPathComponent())
        return PreparedProgram(spec: programSpec, log: logFile(for: bottle, label: hostURL.lastPathComponent))
    }
}
