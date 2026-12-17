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
public struct Winetricks: Sendable {
    public let paths: DecanterPaths
    public let launcher: WineLauncher
    let downloader: Downloader

    /// Official upstream location of the script (LGPL; downloaded at runtime, never bundled).
    public static let scriptDownloadURL =
        URL(string: "https://raw.githubusercontent.com/Winetricks/winetricks/master/src/winetricks")!

    public init(paths: DecanterPaths = .default, launcher: WineLauncher) {
        self.paths = paths
        self.launcher = launcher
        self.downloader = Downloader()
    }

    /// Where `installScript()` puts the script.
    public var managedScriptURL: URL {
        paths.toolsRoot.appendingPathComponent("winetricks")
    }

    /// Homebrew `winetricks` on PATH or /opt/homebrew/bin, /usr/local/bin; else paths.toolsRoot/winetricks.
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
        if fm.isExecutableFile(atPath: managed.path) {
            return managed
        }
        return nil
    }

    /// Downloads the upstream script to toolsRoot/winetricks and chmods 755. Returns it.
    /// The download is checked to really be the shell script (not an HTML error page) before it
    /// is made executable.
    public func installScript() async throws -> URL {
        try paths.ensureDirectories()
        let destination = managedScriptURL
        let staging = paths.toolsRoot.appendingPathComponent(".winetricks.download")
        try? FileManager.default.removeItem(at: staging)
        try await downloader.download(from: Winetricks.scriptDownloadURL, to: staging)

        let data = try Data(contentsOf: staging)
        guard Winetricks.looksLikeWinetricksScript(data) else {
            try? FileManager.default.removeItem(at: staging)
            throw DecanterError.downloadFailed("the downloaded winetricks file is not the expected shell script")
        }
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)],
                                              ofItemAtPath: staging.path)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: staging, to: destination)
        return destination
    }

    /// Runs `winetricks -q <verbs>` with the bottle's environment plus WINE=<wineBinary>,
    /// WINESERVER=<wineserverBinary> (PATH: see `spec`). Waits; logs. Locates or installs the
    /// script first. Throws .unsupported when cabextract is needed but cannot be found.
    /// Returns the result without throwing on a non-zero exit status.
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
        let spec = Winetricks.spec(script: script, verbs: verbs, bottle: bottle, runtime: runtime,
                                   base: ProcessInfo.processInfo.environment)
        if Winetricks.needsCabextract(verbs),
           Winetricks.findExecutable("cabextract", inPath: spec.environment["PATH"] ?? "") == nil {
            throw DecanterError.unsupported(
                "Winetricks needs cabextract to install these components. Install it with Homebrew: "
                + "brew install cabextract")
        }
        if !bottle.isInitialized {
            try await launcher.initializePrefix(bottle)
        }
        let log = launcher.logFile(for: bottle, label: "winetricks")
        return try await ProcessRunner().run(spec, log: log)
    }

    /// Homebrew's bin folders (Apple Silicon, Intel). An app started from Finder or the Dock
    /// gets launchd's minimal PATH, which has neither, so the helpers winetricks needs
    /// (cabextract, 7z, unzstd) would not be found without them.
    static let homebrewBinDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]

    /// Pure: the process spec used by `run`. PATH is the runtime's bin folder, then Homebrew's
    /// bin folders, then the inherited PATH (or the system default), without duplicates.
    public static func spec(script: URL, verbs: [String], bottle: Bottle, runtime: WineRuntime,
                            base: [String: String]) -> ProcessSpec {
        var directories = [runtime.binDirectory.path] + homebrewBinDirectories
        let inherited = base["PATH"].flatMap { $0.isEmpty ? nil : $0 } ?? WineEnvironment.defaultPath
        for directory in inherited.split(separator: ":").map(String.init)
        where !directory.isEmpty && !directories.contains(directory) {
            directories.append(directory)
        }
        let extra: [String: String] = [
            "WINE": runtime.wineBinary.path,
            "WINESERVER": runtime.wineserverBinary.path,
            // Never let the script replace itself with an unverified newer copy.
            "WINETRICKS_LATEST_VERSION_CHECK": "disabled",
            "PATH": directories.joined(separator: ":"),
        ]
        let env = WineEnvironment.make(bottle: bottle, runtime: runtime, base: base, extra: extra)
        return ProcessSpec(executable: script, arguments: ["-q"] + verbs, environment: env,
                           currentDirectory: bottle.url)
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
