import Foundation

/// Where Decanter keeps its data.
///
/// macOS default: `~/Library/Application Support/Decanter`.
/// Other platforms: `$XDG_DATA_HOME/decanter` or `~/.local/share/decanter`.
/// The `DECANTER_HOME` environment variable overrides the root everywhere (used by tests).
public struct DecanterPaths: Sendable, Hashable {
    public var root: URL

    public init(root: URL) { self.root = root }

    public static var `default`: DecanterPaths {
        let env = ProcessInfo.processInfo.environment
        if let custom = env["DECANTER_HOME"], !custom.isEmpty {
            return DecanterPaths(root: URL(fileURLWithPath: custom, isDirectory: true))
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        #if os(macOS)
        return DecanterPaths(root: home.appendingPathComponent("Library/Application Support/Decanter", isDirectory: true))
        #else
        if let xdg = env["XDG_DATA_HOME"], !xdg.isEmpty {
            return DecanterPaths(root: URL(fileURLWithPath: xdg, isDirectory: true).appendingPathComponent("decanter", isDirectory: true))
        }
        return DecanterPaths(root: home.appendingPathComponent(".local/share/decanter", isDirectory: true))
        #endif
    }

    public var bottlesRoot: URL { root.appendingPathComponent("Bottles", isDirectory: true) }
    public var runtimesRoot: URL { root.appendingPathComponent("Runtimes", isDirectory: true) }
    public var logsRoot: URL { root.appendingPathComponent("Logs", isDirectory: true) }
    public var downloadsRoot: URL { root.appendingPathComponent("Downloads", isDirectory: true) }
    public var toolsRoot: URL { root.appendingPathComponent("Tools", isDirectory: true) }
    /// Global preferences (default runtime id, extra runtime paths).
    public var preferencesURL: URL { root.appendingPathComponent("preferences.json") }

    /// Creates every directory above if missing.
    public func ensureDirectories() throws {
        for dir in [root, bottlesRoot, runtimesRoot, logsRoot, downloadsRoot, toolsRoot] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}

/// Global preferences persisted at `DecanterPaths.preferencesURL`.
public struct DecanterPreferences: Codable, Hashable, Sendable {
    public var defaultRuntimeID: String?
    /// Runtimes the user added by hand (kind == .custom).
    public var customRuntimes: [WineRuntime]

    public init(defaultRuntimeID: String? = nil, customRuntimes: [WineRuntime] = []) {
        self.defaultRuntimeID = defaultRuntimeID
        self.customRuntimes = customRuntimes
    }

    public static func load(from paths: DecanterPaths = .default) -> DecanterPreferences {
        guard let data = try? Data(contentsOf: paths.preferencesURL),
              let prefs = try? JSONDecoder().decode(DecanterPreferences.self, from: data) else {
            return DecanterPreferences()
        }
        return prefs
    }

    public func save(to paths: DecanterPaths = .default) throws {
        try paths.ensureDirectories()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(self).write(to: paths.preferencesURL, options: .atomic)
    }
}
