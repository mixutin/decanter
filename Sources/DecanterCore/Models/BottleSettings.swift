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
        dllOverrides: [String: String] = [:]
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
    }
}
