import Foundation

/// A bottle is an isolated Wine prefix plus Decanter's settings for it.
///
/// On disk: `<bottlesRoot>/<directoryName>/bottle.json` and `<...>/prefix/` (the WINEPREFIX).
public struct Bottle: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// `WineRuntime.id` of the runtime this bottle uses. `nil` = use the default runtime.
    public var runtimeID: String?
    public var settings: BottleSettings
    public var programs: [PinnedProgram]
    public var created: Date

    /// Directory holding `bottle.json` and `prefix/`. Set by `BottleStore`; not encoded.
    public var url: URL

    public init(
        id: UUID = UUID(),
        name: String,
        runtimeID: String? = nil,
        settings: BottleSettings = BottleSettings(),
        programs: [PinnedProgram] = [],
        created: Date = Date(),
        url: URL
    ) {
        self.id = id
        self.name = name
        self.runtimeID = runtimeID
        self.settings = settings
        self.programs = programs
        self.created = created
        self.url = url
    }

    /// The WINEPREFIX directory.
    public var prefixURL: URL { url.appendingPathComponent("prefix", isDirectory: true) }
    public var driveC: URL { prefixURL.appendingPathComponent("drive_c", isDirectory: true) }
    public var configURL: URL { url.appendingPathComponent("bottle.json") }
    /// True once `wineboot --init` has populated the prefix.
    public var isInitialized: Bool {
        FileManager.default.fileExists(atPath: prefixURL.appendingPathComponent("system.reg").path)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, runtimeID, settings, programs, created
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        runtimeID = try c.decodeIfPresent(String.self, forKey: .runtimeID)
        settings = try c.decodeIfPresent(BottleSettings.self, forKey: .settings) ?? BottleSettings()
        programs = try c.decodeIfPresent([PinnedProgram].self, forKey: .programs) ?? []
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? Date()
        url = URL(fileURLWithPath: "/") // BottleStore overwrites this after decoding
    }
}

/// A program the user pinned to a bottle (shown in the app, usable for shortcuts).
public struct PinnedProgram: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    /// Windows-style path, e.g. `C:\Program Files\Foo\foo.exe`.
    public var windowsPath: String
    public var arguments: [String]
    /// Extra environment variables for this program only (merged over bottle settings).
    public var environment: [String: String]

    public init(id: UUID = UUID(), name: String, windowsPath: String,
                arguments: [String] = [], environment: [String: String] = [:]) {
        self.id = id
        self.name = name
        self.windowsPath = windowsPath
        self.arguments = arguments
        self.environment = environment
    }
}
