import Foundation

/// A JSON installer recipe. The built-in ones are embedded in `BundledRecipes`.
public struct Recipe: Codable, Hashable, Identifiable, Sendable {
    /// "steam"
    public var id: String
    /// "Steam"
    public var name: String
    public var summary: String
    /// Applied to a newly created bottle.
    public var settings: BottleSettings?
    /// Verbs run before the installer.
    public var winetricks: [String]
    public var installer: Installer?
    /// Windows path pinned afterwards, e.g. "C:\\Program Files (x86)\\Steam\\steam.exe"
    public var launchPath: String?
    public var notes: String?

    public struct Installer: Codable, Hashable, Sendable {
        public var url: URL
        public var fileName: String
        public var sha256: String?
        public var arguments: [String]

        public init(url: URL, fileName: String, sha256: String? = nil, arguments: [String] = []) {
            self.url = url
            self.fileName = fileName
            self.sha256 = sha256
            self.arguments = arguments
        }

        enum CodingKeys: String, CodingKey {
            case url, fileName, sha256, arguments
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            url = try c.decode(URL.self, forKey: .url)
            fileName = try c.decode(String.self, forKey: .fileName)
            sha256 = try c.decodeIfPresent(String.self, forKey: .sha256)
            arguments = try c.decodeIfPresent([String].self, forKey: .arguments) ?? []
        }
    }

    public init(id: String, name: String, summary: String, settings: BottleSettings? = nil,
                winetricks: [String] = [], installer: Installer? = nil, launchPath: String? = nil,
                notes: String? = nil) {
        self.id = id
        self.name = name
        self.summary = summary
        self.settings = settings
        self.winetricks = winetricks
        self.installer = installer
        self.launchPath = launchPath
        self.notes = notes
    }

    enum CodingKeys: String, CodingKey {
        case id, name, summary, settings, winetricks, installer, launchPath, notes
    }

    /// Tolerant decoding: `summary` defaults to "", `winetricks` to [], optionals may be absent.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        settings = try c.decodeIfPresent(BottleSettings.self, forKey: .settings)
        winetricks = try c.decodeIfPresent([String].self, forKey: .winetricks) ?? []
        installer = try c.decodeIfPresent(Installer.self, forKey: .installer)
        launchPath = try c.decodeIfPresent(String.self, forKey: .launchPath)
        notes = try c.decodeIfPresent(String.self, forKey: .notes)
    }

    // MARK: - Loading

    /// Decodes and validates one recipe.
    public static func decode(_ data: Data) throws -> Recipe {
        let recipe: Recipe
        do {
            recipe = try JSONDecoder().decode(Recipe.self, from: data)
        } catch {
            throw DecanterError.invalidFile("recipe is not valid JSON: \(error.localizedDescription)")
        }
        try recipe.validate()
        return recipe
    }

    public static func load(from url: URL) throws -> Recipe {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw DecanterError.invalidFile("cannot read \(url.path)")
        }
        return try decode(data)
    }

    /// Safety checks applied to every recipe before it is used:
    /// non-empty id and name, installer only over HTTPS with a plain file name ending in
    /// .exe or .msi, valid winetricks verbs, and an absolute Windows launch path.
    public func validate() throws {
        guard !id.isEmpty, !name.isEmpty else {
            throw DecanterError.invalidFile("recipe needs an id and a name")
        }
        if let installer = installer {
            guard Recipe.isAllowedInstallerURL(installer.url) else {
                throw DecanterError.invalidFile("recipe \(id): installer must be downloaded over HTTPS")
            }
            guard Recipe.isSafeFileName(installer.fileName) else {
                throw DecanterError.invalidFile("recipe \(id): invalid installer file name")
            }
        }
        for verb in winetricks where !Winetricks.isValidVerb(verb) {
            throw DecanterError.invalidFile("recipe \(id): invalid winetricks verb “\(verb)”")
        }
        if let path = launchPath {
            let scalars = Array(path.unicodeScalars)
            guard scalars.count >= 3, scalars[1] == ":", scalars[2] == "\\" || scalars[2] == "/" else {
                throw DecanterError.invalidFile("recipe \(id): launchPath must be an absolute Windows path")
            }
        }
    }

    /// Installers are only ever downloaded over HTTPS from a named host (no http:, file:, ftp:…).
    public static func isAllowedInstallerURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// A single path component (no separators, not hidden) ending in .exe or .msi.
    static func isSafeFileName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 128, !name.hasPrefix("."),
              !name.contains("/"), !name.contains("\\"), !name.contains(":") else { return false }
        let lower = name.lowercased()
        return lower.hasSuffix(".exe") || lower.hasSuffix(".msi")
    }

    /// All bundled recipes (compiled in, see `BundledRecipes`), sorted by name. Never throws;
    /// skips entries that do not decode or validate. Does not touch `Bundle.module`.
    public static func bundled() -> [Recipe] {
        return bundled(from: BundledRecipes.json)
    }

    /// Decodes and validates each JSON text; drops the ones that fail (including any whose
    /// installer is not HTTPS) and duplicate ids. Sorted by name, then id.
    static func bundled(from texts: [String]) -> [Recipe] {
        var seen = Set<String>()
        var recipes: [Recipe] = []
        for json in texts {
            guard let recipe = try? decode(Data(json.utf8)), !seen.contains(recipe.id) else { continue }
            seen.insert(recipe.id)
            recipes.append(recipe)
        }
        return recipes.sorted { a, b in
            let left = a.name.lowercased()
            let right = b.name.lowercased()
            if left != right { return left < right }
            return a.id < b.id
        }
    }
}
