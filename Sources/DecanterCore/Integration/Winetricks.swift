import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct WinetricksVerb: Hashable, Identifiable, Sendable {
    /// e.g. "vcrun2022"
    public var id: String
    public var title: String
    /// "Runtimes", "Fonts", "DirectX", "Settings"
    public var category: String

    public init(id: String, title: String, category: String) {
        self.id = id
        self.title = title
        self.category = category
    }
}

/// Runs the open-source Winetricks helper script inside a bottle.
///
/// Security model:
/// - The script Decanter downloads itself is pinned to one upstream release tag and checked
///   against a SHA-256 baked into Decanter (`scriptSHA256`); a mismatching file is never run.
///   A Homebrew `winetricks` (installed and updated by the user through Homebrew) is still
///   preferred when present.
/// - The script is never run from where it is stored: each run copies it into the bottle's
///   prefix under an unguessable name (through `SafePath`, so symlinks planted in the prefix
///   cannot redirect the copy) and starts it through `WineLauncher.isolatedSpec`, i.e. inside
///   the same macOS sandbox as every other Wine process of a sandboxed bottle. The sandbox
///   cannot read the user's home folder, which is why the copy is needed at all.
/// - Its download cache (`W_CACHE`, `XDG_CACHE_HOME`) lives in `<prefix>/.decanter-cache`
///   because the home cache is not writable from inside the sandbox. Winetricks verifies the
///   redistributables it downloads against its own SHA-256 list.
public struct Winetricks: Sendable {
    public let paths: DecanterPaths
    public let launcher: WineLauncher
    let downloader: Downloader

    /// The pinned upstream release of the script (a Winetricks git tag).
    public static let scriptVersion = "20260125"

    /// Official upstream location of the pinned script (LGPL; downloaded at runtime, never bundled).
    public static let scriptDownloadURL =
        URL(string: "https://raw.githubusercontent.com/Winetricks/winetricks/20260125/src/winetricks")!

    /// SHA-256 of `src/winetricks` at tag 20260125. Bump together with `scriptVersion`.
    public static let scriptSHA256 = "431f82fc74000e6c864409f1d8fb495d696c03928808e3e8acffc45179312a7b"

    /// Folder inside the prefix used as winetricks' download cache.
    public static let cacheFolderName = ".decanter-cache"

    /// Folder inside the prefix that holds the per-run copy of the script.
    static let stagedToolsFolderName = ".decanter-tools"

    public init(paths: DecanterPaths = .default, launcher: WineLauncher) {
        self.paths = paths
        self.launcher = launcher
        self.downloader = Downloader()
    }

    /// Where `installScript()` puts the pinned, verified script: toolsRoot/winetricks-<version>.
    public var managedScriptURL: URL {
        paths.toolsRoot.appendingPathComponent("winetricks-\(Winetricks.scriptVersion)")
    }

    /// `<prefix>/.decanter-cache`: winetricks' download cache for this bottle.
    public static func cacheDirectory(for bottle: Bottle) -> URL {
        bottle.prefixURL.appendingPathComponent(cacheFolderName, isDirectory: true)
    }

    /// Homebrew `winetricks` on PATH or /opt/homebrew/bin, /usr/local/bin; else the pinned
    /// toolsRoot/winetricks-<version>, but only if its SHA-256 still matches `scriptSHA256`.
    /// (An older unpinned toolsRoot/winetricks from earlier versions is ignored.)
    public func locate() -> URL? {
        let fm = FileManager.default
        var directories: [String] = []
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            directories += path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        }
        directories += ["/opt/homebrew/bin", "/usr/local/bin"]
        for directory in directories {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true)
                .appendingPathComponent("winetricks")
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        let managed = managedScriptURL
        if Winetricks.isVerifiedScript(at: managed) {
            return managed
        }
        return nil
    }

    /// True when `url` is a regular file (not a symlink) whose SHA-256 equals `scriptSHA256`.
    static func isVerifiedScript(at url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let digest = try? SHA256.hex(ofFileAt: url) else { return false }
        return digest == scriptSHA256
    }

    /// Downloads the pinned upstream script to toolsRoot/winetricks-<version>, verifying it
    /// against `scriptSHA256`, and chmods 755. Returns it.
    public func installScript() async throws -> URL {
        try paths.ensureDirectories()
        let destination = managedScriptURL
        let staging = paths.toolsRoot.appendingPathComponent(".winetricks.download")
        try? FileManager.default.removeItem(at: staging)
        // Throws .checksumMismatch (and removes the partial file) when the bytes differ.
        try await downloader.download(from: Winetricks.scriptDownloadURL, to: staging,
                                      expectedSHA256: Winetricks.scriptSHA256)

        let data = try Data(contentsOf: staging)
        guard Winetricks.looksLikeWinetricksScript(data) else {
            try? FileManager.default.removeItem(at: staging)
            throw DecanterError.downloadFailed("the downloaded winetricks file is not the expected shell script")
        }
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)],
                                              ofItemAtPath: staging.path)
        if FileManager.default.fileExists(atPath: destination.path)
            || (try? FileManager.default.destinationOfSymbolicLink(atPath: destination.path)) != nil {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: staging, to: destination)
        return destination
    }

    /// Runs `winetricks -q <verbs>` with the bottle's environment plus WINE=<wineBinary>,
    /// WINESERVER=<wineserverBinary> (PATH: see `spec`). Waits; logs. Locates or installs the
    /// script first. Throws .unsupported when cabextract is needed but cannot be found.
    /// Returns the result without throwing on a non-zero exit status.
    ///
    /// The script runs from a fresh copy inside the prefix, through `launcher.isolatedSpec`, so a
    /// sandboxed bottle's winetricks run gets the same OS sandbox as its Wine processes.
    public func run(verbs: [String], in bottle: Bottle) async throws -> ProcessResult {
        if verbs.isEmpty {
            return ProcessResult(status: 0, output: "")
        }
        for verb in verbs where !Winetricks.isValidVerb(verb) {
            throw DecanterError.unsupported("“\(verb)” is not a valid winetricks verb")
        }
        let runtime = try launcher.runtime(for: bottle)
        try WineLauncher.checkHostCanRun(runtime)
        let script: URL
        if let found = locate() {
            script = found
        } else {
            script = try await installScript()
        }
        let probe = Winetricks.spec(script: script, verbs: verbs, bottle: bottle, runtime: runtime,
                                    base: WineEnvironment.baseEnvironment(for: bottle))
        if Winetricks.needsCabextract(verbs),
           Winetricks.findExecutable("cabextract", inPath: probe.environment["PATH"] ?? "") == nil {
            throw DecanterError.unsupported(
                "Winetricks needs cabextract to install these components. Install it with Homebrew: "
                + "brew install cabextract")
        }
        if !bottle.isInitialized {
            try await launcher.initializePrefix(bottle)
        }

        // Host-side writes into the prefix go through SafePath (the prefix is attacker-writable).
        let prefix = bottle.prefixURL
        try SafePath.ensureRealDirectory(Winetricks.cacheDirectory(for: bottle), inside: prefix)
        let staged = try Winetricks.stageScript(script, in: bottle)
        defer { SafePath.removeItem(staged, inside: prefix) }

        let spec = Winetricks.spec(script: staged, verbs: verbs, bottle: bottle, runtime: runtime,
                                   base: WineEnvironment.baseEnvironment(for: bottle))
        let isolated = try launcher.isolatedSpec(spec, bottle: bottle, runtime: runtime)
        let log = launcher.logFile(for: bottle, label: "winetricks")
        return try await ProcessRunner().run(isolated, log: log)
    }

    /// Copies `script` to `<prefix>/.decanter-tools/winetricks-<random>` (mode 0755) and returns
    /// the copy. The folder is made a real directory inside the prefix first; the copy goes to an
    /// unguessable name, so nothing planted in the prefix can redirect it.
    static func stageScript(_ script: URL, in bottle: Bottle) throws -> URL {
        let prefix = bottle.prefixURL
        let folder = prefix.appendingPathComponent(stagedToolsFolderName, isDirectory: true)
        try SafePath.ensureRealDirectory(folder, inside: prefix)
        // Drop copies left behind by earlier runs that were interrupted (descriptor-based: never
        // follows a link the bottle may have put there).
        SafePath.removeEntries(withPrefix: "winetricks-", in: folder, inside: prefix)
        let destination = folder.appendingPathComponent("winetricks-\(UUID().uuidString)")
        // Read through the resolved source (a Homebrew symlink is fine) and write a new file
        // (O_CREAT | O_EXCL | O_NOFOLLOW under a random name, then renamed into place).
        try SafePath.replaceItem(at: destination, withCopyOf: SafePath.resolved(script), inside: prefix,
                                 mode: 0o755)
        return destination
    }

    /// Homebrew's bin folders (Apple Silicon, Intel). An app started from Finder or the Dock
    /// gets launchd's minimal PATH, which has neither, so the helpers winetricks needs
    /// (cabextract, 7z, unzstd) would not be found without them.
    static let homebrewBinDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]

    /// Pure: the process spec used by `run` (before `isolatedSpec`). PATH is the runtime's bin
    /// folder, then Homebrew's bin folders, then the inherited PATH (or the system default),
    /// without duplicates. The download cache is `<prefix>/.decanter-cache` and the working
    /// directory is the prefix.
    public static func spec(script: URL, verbs: [String], bottle: Bottle, runtime: WineRuntime,
                            base: [String: String]) -> ProcessSpec {
        var directories = [runtime.binDirectory.path] + homebrewBinDirectories
        let inherited = base["PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? WineEnvironment.defaultPath
        for directory in inherited.split(separator: ":").map(String.init)
        where !directory.isEmpty && !directories.contains(directory) {
            directories.append(directory)
        }
        let cache = cacheDirectory(for: bottle).path
        let extra: [String: String] = [
            "WINE": runtime.wineBinary.path,
            "WINESERVER": runtime.wineserverBinary.path,
            // Never let the script replace itself with an unverified newer copy.
            "WINETRICKS_LATEST_VERSION_CHECK": "disabled",
            "PATH": directories.joined(separator: ":"),
            // The home cache is not writable from inside the sandbox.
            "W_CACHE": cache,
            "XDG_CACHE_HOME": cache,
        ]
        let env = WineEnvironment.make(bottle: bottle, runtime: runtime, base: base, extra: extra)
        return ProcessSpec(executable: script, arguments: ["-q"] + verbs, environment: env,
                           currentDirectory: bottle.prefixURL)
    }

    /// Verbs are plain words such as "vcrun2022" or "win10" / "csmt=on". Anything that looks like
    /// an option or contains shell/path characters is rejected.
    public static func isValidVerb(_ verb: String) -> Bool {
        guard !verb.isEmpty, verb.count <= 64, !verb.hasPrefix("-") else { return false }
        return verb.unicodeScalars.allSatisfy { c in
            switch c {
            case "A"..."Z", "a"..."z", "0"..."9", "_", ".", "=", "-":
                return true
            default:
                return false
            }
        }
    }

    /// True unless every verb is a settings verb ("win10", "csmt=on", …), which change the
    /// registry only. Everything else downloads and unpacks redistributables with cabextract.
    static func needsCabextract(_ verbs: [String]) -> Bool {
        let settingsVerbs = Set(commonVerbs.filter { $0.category == "Settings" }.map { $0.id })
        return verbs.contains { verb in !verb.contains("=") && !settingsVerbs.contains(verb) }
    }

    /// First executable named `name` in the ":"-separated absolute directories of `path`.
    static func findExecutable(_ name: String, inPath path: String) -> URL? {
        for directory in path.split(separator: ":") where directory.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true)
                .appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    static func looksLikeWinetricksScript(_ data: Data) -> Bool {
        let head = data.prefix(4096)
        guard head.count > 2, head[head.startIndex] == 0x23, head[head.startIndex + 1] == 0x21 else {
            return false // must start with "#!"
        }
        guard let text = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) else {
            return false
        }
        return text.lowercased().contains("winetricks")
    }

    /// Curated common verbs for the UI.
    public static let commonVerbs: [WinetricksVerb] = [
        WinetricksVerb(id: "vcrun2022", title: "Visual C++ 2015–2022 runtime", category: "Runtimes"),
        WinetricksVerb(id: "vcrun2019", title: "Visual C++ 2015–2019 runtime", category: "Runtimes"),
        WinetricksVerb(id: "vcrun2013", title: "Visual C++ 2013 runtime", category: "Runtimes"),
        WinetricksVerb(id: "vcrun2010", title: "Visual C++ 2010 runtime", category: "Runtimes"),
        WinetricksVerb(id: "vcrun2008", title: "Visual C++ 2008 runtime", category: "Runtimes"),
        WinetricksVerb(id: "dotnet48", title: ".NET Framework 4.8", category: "Runtimes"),
        WinetricksVerb(id: "dotnetdesktop8", title: ".NET 8 Desktop Runtime", category: "Runtimes"),
        WinetricksVerb(id: "xna40", title: "XNA Framework 4.0", category: "Runtimes"),
        WinetricksVerb(id: "physx", title: "PhysX", category: "Runtimes"),
        WinetricksVerb(id: "corefonts", title: "Microsoft core fonts", category: "Fonts"),
        WinetricksVerb(id: "tahoma", title: "Tahoma", category: "Fonts"),
        WinetricksVerb(id: "cjkfonts", title: "CJK fonts", category: "Fonts"),
        WinetricksVerb(id: "fakejapanese", title: "Japanese font substitutes", category: "Fonts"),
        WinetricksVerb(id: "d3dx9", title: "DirectX 9 (d3dx9)", category: "DirectX"),
        WinetricksVerb(id: "d3dx10", title: "DirectX 10 (d3dx10)", category: "DirectX"),
        WinetricksVerb(id: "d3dx11_43", title: "DirectX 11 (d3dx11_43)", category: "DirectX"),
        WinetricksVerb(id: "d3dcompiler_47", title: "D3D shader compiler 47", category: "DirectX"),
        WinetricksVerb(id: "xact", title: "XACT audio", category: "DirectX"),
        WinetricksVerb(id: "dxvk", title: "DXVK", category: "DirectX"),
        WinetricksVerb(id: "win10", title: "Report Windows 10", category: "Settings"),
        WinetricksVerb(id: "win7", title: "Report Windows 7", category: "Settings"),
        WinetricksVerb(id: "fontsmooth=rgb", title: "Subpixel font smoothing", category: "Settings"),
        WinetricksVerb(id: "csmt=on", title: "Enable CSMT", category: "Settings"),
        WinetricksVerb(id: "sound=coreaudio", title: "Use CoreAudio", category: "Settings"),
    ]
}
