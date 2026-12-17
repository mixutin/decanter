import Foundation

/// Windows version reported by Wine (values accepted by `HKCU\Software\Wine\Version`).
public enum WindowsVersion: String, Codable, CaseIterable, Sendable {
    case winxp64, vista, win7, win8, win81, win10, win11

    public var displayName: String {
        switch self {
        case .winxp64: return "Windows XP (64-bit)"
        case .vista: return "Windows Vista"
        case .win7: return "Windows 7"
        case .win8: return "Windows 8"
        case .win81: return "Windows 8.1"
        case .win10: return "Windows 10"
        case .win11: return "Windows 11"
        }
    }
}

/// How Direct3D is translated.
public enum GraphicsBackend: String, Codable, CaseIterable, Sendable {
    /// Wine's built-in D3D → OpenGL translation. Works everywhere, slowest.
    case wined3d
    /// DXVK (D3D9/10/11 → Vulkan) on MoltenVK. Requires DXVK DLLs in the prefix.
    case dxvk
    /// Apple's D3DMetal from the Game Porting Toolkit. Requires a GPTK-enabled runtime.
    case d3dmetal

    public var displayName: String {
        switch self {
        case .wined3d: return "WineD3D (OpenGL)"
        case .dxvk: return "DXVK (Vulkan/MoltenVK)"
        case .d3dmetal: return "D3DMetal (Game Porting Toolkit)"
        }
    }
}

public enum PrefixArch: String, Codable, CaseIterable, Sendable {
    case win64, win32
}

/// How strongly a bottle is separated from the rest of the Mac.
///
/// Stock Wine is not a security boundary: drive Z: maps "/", the user folders inside the prefix
/// are links to ~/Desktop, ~/Documents …, and Windows code can make raw system calls. The levels
/// below add containment on top of Wine. See SECURITY.md for exactly what each one enforces.
public enum IsolationLevel: String, Codable, CaseIterable, Sendable {
    /// Sealed prefix, and every Wine process runs under the macOS sandbox (`sandbox-exec`) with a
    /// profile that only lets it write inside the bottle's prefix and keeps it out of your home
    /// folder. The default.
    case sandboxed
    /// Sealed prefix (no drive Z:, no links to your folders, no Mac menu entries), but no OS
    /// sandbox. A compatibility fallback: a program written to attack Wine can still reach your files.
    case sealed
    /// Stock Wine: drive Z: is your whole Mac and the Windows user folders are your real folders.
    case open

    public var displayName: String {
        switch self {
        case .sandboxed: return "Sandboxed (recommended)"
        case .sealed: return "Sealed folders only"
        case .open: return "Open (no protection)"
        }
    }

    public var summary: String {
        switch self {
        case .sandboxed:
            return "Windows programs can change files only inside this bottle, cannot read your "
                + "personal files, and cannot start Mac helpers such as AppleScript. Uses the macOS sandbox."
        case .sealed:
            return "The bottle has no drive for your Mac's disk and no links to your folders, but macOS "
                + "does not sandbox it. Malware written to attack Wine could still reach your files. "
                + "Use only if a program does not work sandboxed."
        case .open:
            return "No protection: drive Z: is your whole Mac and Desktop, Documents and Downloads are "
                + "your real folders. Windows programs, and any malware in them, can read, change and "
                + "delete your files and install things that start with your Mac."
        }
    }
}

public struct BottleSettings: Codable, Hashable, Sendable {
    public var windowsVersion: WindowsVersion
    public var arch: PrefixArch
    public var graphics: GraphicsBackend
    /// WINEESYNC=1
    public var esync: Bool
    /// WINEMSYNC=1 (Mach-semaphore sync; macOS-only, preferred over esync when supported)
    public var msync: Bool
    /// `HKCU\Software\Wine\Mac Driver\RetinaMode` = y
    public var retinaMode: Bool
    /// MTL_HUD_ENABLED=1
    public var metalHUD: Bool
    /// DXVK_ASYNC=1 (only meaningful with .dxvk)
    public var dxvkAsync: Bool
    /// Value of WINEDEBUG. Default "-all" silences Wine's debug channels.
    public var wineDebug: String
    /// Extra env vars applied to every process in the bottle.
    public var environment: [String: String]
    /// Extra WINEDLLOVERRIDES entries, e.g. ["dinput8": "n,b"].
    public var dllOverrides: [String: String]
    /// Containment level. Default (also for bottles saved before this setting existed): .sandboxed.
    public var isolation: IsolationLevel
    /// Whether programs may use the network (enforced only when `isolation == .sandboxed`).
    public var networkAccess: Bool
    /// Absolute Mac folders the bottle may READ (never write) while sandboxed. They are not
    /// mapped as drives; a program reaches files there only once they are copied into the bottle.
    public var sharedFolders: [String]
    /// Whether sandboxed programs may use the Mac clipboard (copy and paste between Mac apps and
    /// Windows programs). When off, the pasteboard service is blocked for the bottle, so a program
    /// cannot read what you copy elsewhere (e.g. passwords). Enforced only when sandboxed.
    public var clipboardAccess: Bool

    public init(
        windowsVersion: WindowsVersion = .win10,
        arch: PrefixArch = .win64,
        graphics: GraphicsBackend = .wined3d,
        esync: Bool = false,
        msync: Bool = true,
        retinaMode: Bool = false,
        metalHUD: Bool = false,
        dxvkAsync: Bool = true,
        wineDebug: String = "-all",
        environment: [String: String] = [:],
        dllOverrides: [String: String] = [:],
        isolation: IsolationLevel = .sandboxed,
        networkAccess: Bool = true,
        sharedFolders: [String] = [],
        clipboardAccess: Bool = true
    ) {
        self.windowsVersion = windowsVersion
        self.arch = arch
        self.graphics = graphics
        self.esync = esync
        self.msync = msync
        self.retinaMode = retinaMode
        self.metalHUD = metalHUD
        self.dxvkAsync = dxvkAsync
        self.wineDebug = wineDebug
        self.environment = environment
        self.dllOverrides = dllOverrides
        self.isolation = isolation
        self.networkAccess = networkAccess
        self.sharedFolders = sharedFolders
        self.clipboardAccess = clipboardAccess
    }

    // Tolerant decoding: missing keys fall back to defaults so old bottle.json files keep loading.
    public init(from decoder: Decoder) throws {
        let d = BottleSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        windowsVersion = try c.decodeIfPresent(WindowsVersion.self, forKey: .windowsVersion) ?? d.windowsVersion
        arch = try c.decodeIfPresent(PrefixArch.self, forKey: .arch) ?? d.arch
        graphics = try c.decodeIfPresent(GraphicsBackend.self, forKey: .graphics) ?? d.graphics
        esync = try c.decodeIfPresent(Bool.self, forKey: .esync) ?? d.esync
        msync = try c.decodeIfPresent(Bool.self, forKey: .msync) ?? d.msync
        retinaMode = try c.decodeIfPresent(Bool.self, forKey: .retinaMode) ?? d.retinaMode
        metalHUD = try c.decodeIfPresent(Bool.self, forKey: .metalHUD) ?? d.metalHUD
        dxvkAsync = try c.decodeIfPresent(Bool.self, forKey: .dxvkAsync) ?? d.dxvkAsync
        wineDebug = try c.decodeIfPresent(String.self, forKey: .wineDebug) ?? d.wineDebug
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? d.environment
        dllOverrides = try c.decodeIfPresent([String: String].self, forKey: .dllOverrides) ?? d.dllOverrides
        // An unknown isolation value (e.g. written by a newer version) falls back to the safest level.
        isolation = (try? c.decodeIfPresent(IsolationLevel.self, forKey: .isolation)) ?? d.isolation
        networkAccess = try c.decodeIfPresent(Bool.self, forKey: .networkAccess) ?? d.networkAccess
        sharedFolders = try c.decodeIfPresent([String].self, forKey: .sharedFolders) ?? d.sharedFolders
        clipboardAccess = try c.decodeIfPresent(Bool.self, forKey: .clipboardAccess) ?? d.clipboardAccess
    }
}
