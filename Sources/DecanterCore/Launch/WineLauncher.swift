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
///
/// Every Wine process (wineboot, reg, programs, tools, wineserver) is started through
/// `isolatedSpec`, which wraps it in the macOS sandbox for `.sandboxed` bottles, and bottles that
/// are not `.open` are sealed (`PrefixSealer`) after `wineboot --init` and before every launch.
public final class WineLauncher: @unchecked Sendable {
    public let store: BottleStore
    public let discovery: RuntimeDiscovery
    public let runner: ProcessRunner
    /// The user's home folder, which sandboxed bottles may not read or write.
    public let homeDirectory: URL

    public init(store: BottleStore, discovery: RuntimeDiscovery = RuntimeDiscovery(),
                runner: ProcessRunner = ProcessRunner(),
                homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.store = store
        self.discovery = discovery
        self.runner = runner
        self.homeDirectory = homeDirectory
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
                                       base: WineEnvironment.baseEnvironment(for: bottle),
                                       extra: extraEnvironment)
        return ProcessSpec(executable: runtime.wineBinary, arguments: wineArguments,
                           environment: env, currentDirectory: currentDirectory)
    }

    /// Spec for `wineserver <args>` in this bottle.
    public func wineserverSpec(bottle: Bottle, arguments: [String]) throws -> ProcessSpec {
        let runtime = try self.runtime(for: bottle)
        try WineLauncher.checkHostCanRun(runtime)
        let env = WineEnvironment.make(bottle: bottle, runtime: runtime,
                                       base: WineEnvironment.baseEnvironment(for: bottle))
        return ProcessSpec(executable: runtime.wineserverBinary, arguments: arguments, environment: env)
    }

    /// `spec(...)` wrapped by `isolatedSpec`: what Decanter actually runs.
    func isolatedWineSpec(bottle: Bottle, wineArguments: [String], extraEnvironment: [String: String] = [:],
                          currentDirectory: URL? = nil) throws -> ProcessSpec {
        let raw = try spec(bottle: bottle, wineArguments: wineArguments, extraEnvironment: extraEnvironment,
                           currentDirectory: currentDirectory)
        return try isolatedSpec(raw, bottle: bottle, runtime: try runtime(for: bottle))
    }

    /// `wineserverSpec(...)` wrapped by `isolatedSpec`.
    func isolatedWineserverSpec(bottle: Bottle, arguments: [String]) throws -> ProcessSpec {
        let raw = try wineserverSpec(bottle: bottle, arguments: arguments)
        return try isolatedSpec(raw, bottle: bottle, runtime: try runtime(for: bottle))
    }

    // MARK: - Isolation

    /// `<paths.root>/Sandbox/<bottle id>.sb`: the bottle's sandbox profile. Outside the bottle, so
    /// nothing running in the bottle can change it.
    public func sandboxProfileURL(for bottle: Bottle) -> URL {
        store.paths.root
            .appendingPathComponent("Sandbox", isDirectory: true)
            .appendingPathComponent(bottle.id.uuidString.lowercased() + ".sb")
    }

    /// The process Decanter must really start for `spec` (a Wine process of `bottle`).
    ///
    /// `.sandboxed` on a host with sandbox-exec: makes sure the prefix is a real folder inside
    /// the bottle, creates Wine's per-user server folder (`/private/tmp/.wine-<uid>`, mode 0700,
    /// which the profile does not let the bottle create or change), (re)writes the profile
    /// (`sandboxProfileURL`, mode 0644) and returns
    /// `/usr/bin/sandbox-exec -f <profile> <executable> <arguments…>` with the same environment
    /// and working directory. `spec.executable`, when outside the runtime, is added to the readable and executable paths
    /// (e.g. a winetricks script staged in the prefix). DYLD_* variables are passed again through
    /// `/usr/bin/env` because macOS strips them when starting a protected system binary such as
    /// sandbox-exec. `.sandboxed` on a host without sandbox-exec (Linux, tests), `.sealed` and
    /// `.open`: `spec` unchanged.
    public func isolatedSpec(_ spec: ProcessSpec, bottle: Bottle, runtime: WineRuntime,
                             extraReadable: [URL] = [], extraWritable: [URL] = []) throws -> ProcessSpec {
        guard bottle.settings.isolation == .sandboxed, SandboxProfile.isSupported else { return spec }
        // A program in the bottle could have replaced the prefix with a link to, say, the home
        // folder; the profile would then allow writing there.
        try SafePath.ensureRealDirectory(bottle.prefixURL, inside: bottle.url)
        try WineLauncher.prepareWineServerRoot(SandboxProfile.wineServerRoot(uid: UInt32(getuid())))
        // The runtime's own binaries are covered by the runtime rules; anything else started
        // directly (the staged winetricks script) is allowed by its exact path.
        let extraExecutable = SafePath.isInside(spec.executable, root: runtime.root) ? [] : [spec.executable]
        let profile = SandboxProfile.make(bottle: bottle, runtime: runtime, home: homeDirectory,
                                          extraReadable: extraReadable + extraExecutable,
                                          extraWritable: extraWritable,
                                          extraExecutable: extraExecutable)
        let profileURL = sandboxProfileURL(for: bottle)
        let fm = FileManager.default
        try fm.createDirectory(at: profileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(profile.utf8).write(to: profileURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o644)], ofItemAtPath: profileURL.path)
        return WineLauncher.sandboxed(spec, profilePath: profileURL.path)
    }

    /// Creates Wine's server folder (mode 0700) when missing. Sandboxed bottles may not create or
    /// rename it themselves (only their own server directory inside it), so no bottle can plant or
    /// hijack another bottle's wineserver there.
    static func prepareWineServerRoot(_ path: String) throws {
        if mkdir(path, 0o700) != 0 && errno != EEXIST {
            throw DecanterError.unsupported("cannot create \(path) (error \(errno))")
        }
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR),
              info.st_uid == getuid() else {
            throw DecanterError.unsupported("\(path) is not a folder owned by you; remove it and try again")
        }
        if (info.st_mode & 0o077) != 0 {
            _ = chmod(path, 0o700)
        }
    }

    static let envPath = "/usr/bin/env"

    /// Pure: `spec` run as `sandbox-exec -f <profilePath> [/usr/bin/env DYLD_…=…] <executable> <args…>`.
    static func sandboxed(_ spec: ProcessSpec, profilePath: String) -> ProcessSpec {
        var arguments = ["-f", profilePath]
        let dyldKeys = spec.environment.keys
            .filter { $0.hasPrefix("DYLD_") && ShortcutBuilder.isValidVariableName($0) }
            .sorted()
        // env would read an executable path containing "=" as one more assignment.
        if !dyldKeys.isEmpty && !spec.executable.path.contains("=") {
            arguments.append(envPath)
            arguments += dyldKeys.map { "\($0)=\(spec.environment[$0] ?? "")" }
        }
        arguments.append(spec.executable.path)
        arguments += spec.arguments
        return ProcessSpec(executable: URL(fileURLWithPath: SandboxProfile.sandboxExecPath),
                           arguments: arguments, environment: spec.environment,
                           currentDirectory: spec.currentDirectory)
    }

    /// For bottles that are not `.open`: makes sure the prefix is a real folder inside the bottle
    /// and runs `PrefixSealer.seal`. Returns the changes made. Cheap and idempotent; runs before
    /// every launch.
    @discardableResult
    public func sealIfNeeded(_ bottle: Bottle) throws -> [String] {
        guard bottle.settings.isolation != .open else { return [] }
        try SafePath.ensureRealDirectory(bottle.prefixURL, inside: bottle.url)
        return try PrefixSealer.seal(prefix: bottle.prefixURL)
    }

    // MARK: - Prefix management

    /// `wineboot --init`, then applies RegistryCommand.commands(for:). Waits. Logs to logFile(…).
    public func initializePrefix(_ bottle: Bottle) async throws {
        guard bottle.settings.arch.isSupportedOnThisHost else {
            throw DecanterError.unsupported(PrefixArch.win32UnsupportedMessage)
        }
        try SafePath.ensureRealDirectory(bottle.prefixURL, inside: bottle.url)
        let log = logFile(for: bottle, label: "init")
        let boot = try isolatedWineSpec(bottle: bottle, wineArguments: ["wineboot", "--init"])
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
        // wineboot created drive Z: → / and links to ~/Desktop, ~/Documents …: cut them.
        try sealIfNeeded(bottle)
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
            let regSpec = try isolatedWineSpec(bottle: bottle, wineArguments: arguments)
            let result = try await runner.run(regSpec, log: log)
            guard result.status == 0 else {
                throw DecanterError.processFailed(command: regSpec.commandLine, status: result.status,
                                                  output: result.output)
            }
        }
    }

    /// `wineserver -w`: waits until the bottle's wineserver has exited (registry saved).
    private func waitForWineserver(_ bottle: Bottle, log: URL?) async throws {
        let waitSpec = try isolatedWineserverSpec(bottle: bottle, arguments: ["-w"])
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
        try sealIfNeeded(bottle)
        let toolSpec = try isolatedWineSpec(bottle: bottle, wineArguments: tool.wineArguments)
        return try runner.spawn(toolSpec, log: logFile(for: bottle, label: tool.rawValue))
    }

    /// `wineserver -k` for the bottle (waits). A non-zero status (e.g. no server running) is ignored.
    public func killAll(in bottle: Bottle) async throws {
        let killSpec = try isolatedWineserverSpec(bottle: bottle, arguments: ["-k"])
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
    /// Windows paths are mapped through the bottle's (sealed) dosdevices; Mac paths count as
    /// chosen by the user.
    func resolveProgram(_ program: String, in bottle: Bottle) throws -> ResolvedProgram {
        let url: URL
        let isWindowsPath = WineLauncher.looksLikeWindowsPath(program)
        if isWindowsPath {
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
        return ResolvedProgram(url: url, chosenByUser: !isWindowsPath)
    }

    private struct PreparedProgram {
        var spec: ProcessSpec
        var log: URL
    }

    /// Folder (inside drive_c) that files from outside an isolated bottle are copied into.
    public static func stagingFolder(for bottle: Bottle) -> URL {
        bottle.driveC.appendingPathComponent("users/Public/Downloads/Decanter", isDirectory: true)
    }

    /// Where the program a launch names lives, and whether the user picked it from outside.
    struct ResolvedProgram {
        var url: URL
        /// True for a Mac path given by the user (file picker, drag and drop, CLI argument):
        /// only such files may be copied into the bottle. Windows paths come from the bottle's
        /// own content (Start Menu, pins, recipes) and must stay inside drive C:.
        var chosenByUser: Bool
    }

    /// `hostURL` itself when Wine can see it in this bottle: it is inside drive_c, or the bottle
    /// is `.open` and drive Z: still maps the Mac disk. Otherwise (a sealed or sandboxed bottle,
    /// or one without Z:) a file the user chose (`chosenByUser`) is copied into
    /// `stagingFolder(for:)`, replacing an earlier copy, and the copy is returned. Anything else
    /// is refused: a path that came from the bottle's own content (a Start Menu shortcut, a
    /// drive letter) and leads outside drive C: could be a planted link to a private file, and
    /// copying it would hand that file to the program.
    ///
    /// The copy is made through `SafePath.replaceItem` (descriptor-based, never follows a link
    /// in the prefix). Its source is resolved first and must be a regular file outside the bottle
    /// folder.
    public static func stagedProgramURL(_ hostURL: URL, in bottle: Bottle, chosenByUser: Bool = true) throws -> URL {
        let mapper = PathMapper(prefix: bottle.prefixURL)
        let driveC = bottle.driveC
        let resolvedHost = SafePath.resolved(hostURL)
        if mapper.isInsideDriveC(hostURL) && (bottle.settings.isolation == .open || chosenByUser
                                              || SafePath.isInside(resolvedHost, root: driveC)) {
            return hostURL
        }
        if bottle.settings.isolation == .open && mapper.driveRoot(letter: "z") != nil {
            return hostURL
        }
        guard chosenByUser else {
            throw DecanterError.unsupported(
                "“\(TextSanitizer.visible(hostURL.lastPathComponent))” is not on the bottle's drive C:; "
                + "Decanter does not copy files named by the bottle's own shortcuts or drives.")
        }
        let lexicallyInBottle = SafePath.relativeComponents(of: hostURL, below: bottle.url) != nil
        if lexicallyInBottle || SafePath.isInside(resolvedHost, root: bottle.url)
            || SafePath.isInside(hostURL.deletingLastPathComponent(), root: bottle.url) {
            throw DecanterError.unsupported(
                "“\(TextSanitizer.visible(hostURL.lastPathComponent))” leads to a file in the bottle outside drive C:; refusing to copy it.")
        }
        let copy = stagingFolder(for: bottle).appendingPathComponent(hostURL.lastPathComponent)
        try SafePath.replaceItem(at: copy, withCopyOf: resolvedHost, inside: bottle.url)
        return copy
    }

    private func prepareProgram(bottle: Bottle, program: String, arguments: [String],
                                environment: [String: String]) async throws -> PreparedProgram {
        if !bottle.isInitialized {
            try await initializePrefix(bottle)
        }
        try sealIfNeeded(bottle)
        let resolved = try resolveProgram(program, in: bottle)
        let hostURL = try WineLauncher.stagedProgramURL(resolved.url, in: bottle,
                                                        chosenByUser: resolved.chosenByUser)
        let wineArgs = WineLauncher.wineArguments(forProgramAt: hostURL, arguments: arguments,
                                                  prefix: bottle.prefixURL)
        let programSpec = try isolatedWineSpec(bottle: bottle, wineArguments: wineArgs,
                                   extraEnvironment: environment,
                                   currentDirectory: hostURL.deletingLastPathComponent())
        return PreparedProgram(spec: programSpec, log: logFile(for: bottle, label: hostURL.lastPathComponent))
    }
}
