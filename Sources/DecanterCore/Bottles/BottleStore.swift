import Foundation

/// Reads and writes bottles under `DecanterPaths.bottlesRoot`.
///
/// Layout: `<bottlesRoot>/<directory>/bottle.json` plus `<directory>/prefix/` (the WINEPREFIX,
/// created by `wineboot`). Mutating operations are serialised with an internal lock.
public final class BottleStore: @unchecked Sendable {
    public let paths: DecanterPaths
    private let lock = NSLock()

    static let configFileName = "bottle.json"

    public init(paths: DecanterPaths = .default) {
        self.paths = paths
    }

    // MARK: - Reading

    /// Every bottle under bottlesRoot with a readable bottle.json, sorted by name (case-insensitive).
    public func list() throws -> [Bottle] {
        let fm = FileManager.default
        let root = paths.bottlesRoot
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        let entries = try fm.contentsOfDirectory(atPath: root.path)
        var bottles: [Bottle] = []
        for entry in entries where !entry.hasPrefix(".") {
            let dir = root.appendingPathComponent(entry, isDirectory: true)
            if let bottle = try? load(directory: dir) {
                bottles.append(bottle)
            }
        }
        bottles.sort { a, b in
            let la = a.name.lowercased()
            let lb = b.name.lowercased()
            if la != lb { return la < lb }
            return a.id.uuidString < b.id.uuidString
        }
        return bottles
    }

    /// Decodes `<directory>/bottle.json` and sets `url` to `directory`.
    public func load(directory: URL) throws -> Bottle {
        let data = try Data(contentsOf: directory.appendingPathComponent(BottleStore.configFileName))
        var bottle = try BottleStore.makeDecoder().decode(Bottle.self, from: data)
        bottle.url = directory
        return bottle
    }

    /// Lookup by exact UUID string, else case-insensitive name. Throws .bottleNotFound.
    public func bottle(named nameOrID: String) throws -> Bottle {
        let all = try list()
        if let uuid = UUID(uuidString: nameOrID), let match = all.first(where: { $0.id == uuid }) {
            return match
        }
        let lower = nameOrID.lowercased()
        if let match = all.first(where: { $0.name.lowercased() == lower }) {
            return match
        }
        throw DecanterError.bottleNotFound(nameOrID)
    }

    // MARK: - Writing

    /// Creates directory + bottle.json (does NOT run wineboot).
    public func create(name: String, runtimeID: String? = nil,
                       settings: BottleSettings = BottleSettings()) throws -> Bottle {
        lock.lock()
        defer { lock.unlock() }

        try validateNewName(name, excluding: nil)
        guard settings.arch.isSupportedOnThisHost else {
            throw DecanterError.unsupported(PrefixArch.win32UnsupportedMessage)
        }
        try paths.ensureDirectories()
        let dir = uniqueDirectory(for: name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let bottle = Bottle(name: name, runtimeID: runtimeID, settings: settings, url: dir)
        do {
            try write(bottle)
        } catch {
            try? FileManager.default.removeItem(at: dir)
            throw error
        }
        return bottle
    }

    /// Writes bottle.json atomically (pretty-printed, sorted keys, ISO-8601 dates).
    public func save(_ bottle: Bottle) throws {
        lock.lock()
        defer { lock.unlock() }
        try write(bottle)
    }

    /// Renames (validates name) and saves. Directory is not moved.
    public func rename(_ bottle: Bottle, to newName: String) throws -> Bottle {
        lock.lock()
        defer { lock.unlock() }

        try validateNewName(newName, excluding: bottle.id)
        var renamed = bottle
        renamed.name = newName
        try write(renamed)
        return renamed
    }

    /// Removes the bottle directory entirely.
    public func delete(_ bottle: Bottle) throws {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        guard fm.fileExists(atPath: bottle.url.path) else {
            throw DecanterError.bottleNotFound(bottle.name)
        }
        try fm.removeItem(at: bottle.url)
    }

    /// Copies the whole bottle directory to a new one with a new id and name.
    public func duplicate(_ bottle: Bottle, as newName: String) throws -> Bottle {
        lock.lock()
        defer { lock.unlock() }

        let fm = FileManager.default
        guard fm.fileExists(atPath: bottle.url.path) else {
            throw DecanterError.bottleNotFound(bottle.name)
        }
        try validateNewName(newName, excluding: nil)
        try paths.ensureDirectories()
        let dest = uniqueDirectory(for: newName)
        // Descriptor-based copy that never follows a link inside the bottle and skips FIFOs and
        // devices: a program in the bottle may have prepared its prefix to trap a plain copy
        // (links to private files, folders swapped for links while copying). Callers stop the
        // bottle's programs first.
        do {
            try SafePath.copyTree(from: bottle.url, to: dest)
        } catch {
            if let parent = try? SafePath.openDirectory(dest.deletingLastPathComponent(),
                                                        inside: dest.deletingLastPathComponent(), repair: false) {
                SafePath.removeTree(dest.lastPathComponent, in: parent)
                close(parent)
            }
            throw error
        }
        let copy = Bottle(
            id: UUID(),
            name: newName,
            runtimeID: bottle.runtimeID,
            settings: bottle.settings,
            programs: bottle.programs,
            created: Date(),
            url: dest
        )
        do {
            try write(copy)
        } catch {
            try? fm.removeItem(at: dest)
            throw error
        }
        return copy
    }

    // MARK: - Names

    /// 1–64 characters, no "/" or ":", not "." or "..".
    public static func isValidName(_ name: String) -> Bool {
        let count = name.count
        guard count >= 1 && count <= 64 else { return false }
        if name == "." || name == ".." { return false }
        if name.contains("/") || name.contains(":") { return false }
        return true
    }

    /// Directory name for a bottle name: unsafe characters become "-".
    static func directoryName(for name: String) -> String {
        let extraAllowed: Set<Character> = [" ", "-", "_", ".", "(", ")", "[", "]", "+", ",", "&"]
        var out = ""
        for ch in name {
            if ch.isLetter || ch.isNumber || extraAllowed.contains(ch) {
                out.append(ch)
            } else {
                out.append("-")
            }
        }
        out = out.trimmingCharacters(in: .whitespaces)
        if out.hasPrefix(".") {
            out = "-" + String(out.dropFirst())
        }
        if out.isEmpty {
            out = "Bottle"
        }
        return out
    }

    // MARK: - Private helpers

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    /// Caller must hold `lock`.
    private func write(_ bottle: Bottle) throws {
        try FileManager.default.createDirectory(at: bottle.url, withIntermediateDirectories: true)
        let data = try BottleStore.makeEncoder().encode(bottle)
        try data.write(to: bottle.configURL, options: .atomic)
    }

    /// Caller must hold `lock` (list() itself does not lock).
    private func validateNewName(_ name: String, excluding id: UUID?) throws {
        guard BottleStore.isValidName(name) else {
            throw DecanterError.invalidBottleName(name)
        }
        let lower = name.lowercased()
        let existing = try list()
        if existing.contains(where: { $0.id != id && $0.name.lowercased() == lower }) {
            throw DecanterError.bottleAlreadyExists(name)
        }
    }

    private func uniqueDirectory(for name: String) -> URL {
        let fm = FileManager.default
        let base = BottleStore.directoryName(for: name)
        var candidate = base
        var n = 2
        while fm.fileExists(atPath: paths.bottlesRoot.appendingPathComponent(candidate).path) {
            candidate = "\(base) \(n)"
            n += 1
        }
        return paths.bottlesRoot.appendingPathComponent(candidate, isDirectory: true)
    }
}
