import Foundation

public enum RuntimeKind: String, Codable, Sendable {
    /// Downloaded and installed by Decanter into `DecanterPaths.runtimesRoot`.
    case managed
    /// Found in a Homebrew prefix (e.g. `brew install --cask wine-stable` / `gcenx/wine/wine-crossover`).
    case homebrew
    /// A Wine `.app` bundle in /Applications (e.g. "Wine Stable.app").
    case appBundle
    /// Apple's Game Porting Toolkit / a D3DMetal-enabled build.
    case gptk
    /// Added by hand by the user.
    case custom
}

/// One Wine installation Decanter can launch programs with.
public struct WineRuntime: Codable, Hashable, Identifiable, Sendable {
    /// Stable identifier, e.g. "managed:wine-stable-10.0" or "homebrew:/opt/homebrew".
    public var id: String
    public var name: String
    public var version: String?
    public var kind: RuntimeKind
    /// Directory that contains `bin/` (and usually `lib/`).
    public var root: URL
    /// True if this runtime ships D3DMetal (enables `.d3dmetal`).
    public var supportsD3DMetal: Bool

    public init(id: String, name: String, version: String? = nil, kind: RuntimeKind,
                root: URL, supportsD3DMetal: Bool = false) {
        self.id = id
        self.name = name
        self.version = version
        self.kind = kind
        self.root = root
        self.supportsD3DMetal = supportsD3DMetal
    }

    public var binDirectory: URL { root.appendingPathComponent("bin", isDirectory: true) }

    /// `bin/wine64` when present (older builds), otherwise `bin/wine` (Wine ≥ 9 WoW64 builds).
    public var wineBinary: URL {
        let wine64 = binDirectory.appendingPathComponent("wine64")
        if FileManager.default.isExecutableFile(atPath: wine64.path) { return wine64 }
        return binDirectory.appendingPathComponent("wine")
    }

    public var wineserverBinary: URL { binDirectory.appendingPathComponent("wineserver") }

    /// Directories to put on DYLD_FALLBACK_LIBRARY_PATH (only those that exist).
    public var libraryDirectories: [URL] {
        ["lib", "lib64", "lib/external"]
            .map { root.appendingPathComponent($0, isDirectory: true) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}
