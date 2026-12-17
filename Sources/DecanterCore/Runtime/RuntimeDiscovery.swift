import Foundation

/// Finds Wine installations on this machine. Never spawns processes.
public struct RuntimeDiscovery: Sendable {
    public let paths: DecanterPaths
    /// Extra places to look instead of the platform defaults (nil = platform defaults).
    /// Each root may be a `.app` bundle, a directory containing `.app` bundles, or a Wine prefix
    /// directory containing `bin/wine` (kind `.gptk` when its path mentions
    /// "game-porting-toolkit", otherwise `.custom`). Managed and custom runtimes are always included.
    public let searchRoots: [URL]?

    public init(paths: DecanterPaths = .default,
                searchRoots: [URL]? = nil) {
        self.paths = paths
        self.searchRoots = searchRoots
    }

    /// All runtimes found, de-duplicated by resolved `root` path, sorted managed → gptk →
    /// appBundle → homebrew → custom, then by version descending.
    public func discover() -> [WineRuntime] {
        var found: [WineRuntime] = []
        found.append(contentsOf: managedRuntimes())
        found.append(contentsOf: customRuntimes())
        if let roots = searchRoots {
            for root in roots {
                found.append(contentsOf: RuntimeDiscovery.runtimes(inSearchRoot: root))
            }
        } else {
            found.append(contentsOf: platformDefaultRuntimes())
        }
        return RuntimeDiscovery.sortAndDeduplicate(found)
    }

    /// The runtime with this id, or nil.
    public func runtime(id: String) -> WineRuntime? {
        return discover().first(where: { $0.id == id })
    }

    /// preferences.defaultRuntimeID if it resolves, else the first of discover(), else nil.
    public func defaultRuntime() -> WineRuntime? {
        let all = discover()
        let preferences = DecanterPreferences.load(from: paths)
        if let wanted = preferences.defaultRuntimeID,
           let match = all.first(where: { $0.id == wanted }) {
            return match
        }
        return all.first
    }

    /// Validates `root` (must contain an executable bin/wine or bin/wine64) and returns a runtime
    /// of the given kind. Id is "<kind>:<root path>". Version comes from the enclosing app's
    /// Info.plist when `root` is `<App>.app/Contents/Resources/wine`, else nil.
    public static func inspect(root: URL, kind: RuntimeKind, name: String? = nil) -> WineRuntime? {
        let base = root.standardizedFileURL
        guard hasWineBinary(base) else { return nil }
        let version = appBundleVersion(forWineRoot: base)
        let displayName: String
        if let given = name, !given.isEmpty {
            displayName = given
        } else {
            displayName = defaultName(forWineRoot: base)
        }
        return WineRuntime(id: "\(kind.rawValue):\(base.path)",
                           name: displayName,
                           version: version,
                           kind: kind,
                           root: base,
                           supportsD3DMetal: hasD3DMetal(base))
    }

    /// Parses `wine --version` output: "wine-10.0 (Staging)" → "10.0", "wine-9.0" → "9.0".
    public static func parseVersion(_ output: String) -> String? {
        for rawLine in output.split(whereSeparator: { $0.isNewline }) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard let range = line.range(of: "wine-") else { continue }
            let rest = line[range.upperBound...]
            let version = rest.prefix(while: { !$0.isWhitespace && $0 != "(" && $0 != ")" })
            if let first = version.first, first.isASCII, first.isNumber {
                return String(version)
            }
        }
        return nil
    }

    // MARK: - Sources

    func managedRuntimes() -> [WineRuntime] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: paths.runtimesRoot,
                                                        includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]) else {
            return []
        }
        var result: [WineRuntime] = []
        let sortedEntries = entries.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for entry in sortedEntries {
            if let runtime = RuntimeDiscovery.loadManagedRuntime(at: entry) {
                result.append(runtime)
            }
        }
        return result
    }

    /// Reads `<dir>/runtime.json`. The stored root may be a file URL string, an absolute path or a
    /// path relative to `dir`; if it no longer points at a Wine root (e.g. the data folder moved),
    /// the root is searched for again inside `dir`.
    static func loadManagedRuntime(at dir: URL) -> WineRuntime? {
        let manifest = dir.appendingPathComponent("runtime.json")
        guard let data = try? Data(contentsOf: manifest),
              let object = try? JSONSerialization.jsonObject(with: data, options: []),
              let dict = object as? [String: Any] else {
            return nil
        }

        var root: URL? = nil
        if let rootString = dict["root"] as? String, !rootString.isEmpty {
            var candidate: URL? = nil
            if rootString.hasPrefix("file:") {
                candidate = URL(string: rootString)
            } else if rootString.hasPrefix("/") {
                candidate = URL(fileURLWithPath: rootString, isDirectory: true)
            } else {
                candidate = dir.appendingPathComponent(rootString, isDirectory: true)
            }
            if let found = candidate, hasWineBinary(found) {
                root = found.standardizedFileURL
            }
        }
        if root == nil {
            root = RuntimeInstaller.findWineRoot(in: dir)
        }
        guard let wineRoot = root else { return nil }

        let dirName = dir.lastPathComponent
        var id = "managed:\(dirName)"
        if let storedID = dict["id"] as? String, !storedID.isEmpty {
            id = storedID
        }
        var name = dirName
        if let storedName = dict["name"] as? String, !storedName.isEmpty {
            name = storedName
        }
        let version = dict["version"] as? String
        let flagged = boolValue(dict["supportsD3DMetal"])
        return WineRuntime(id: id, name: name, version: version, kind: .managed,
                           root: wineRoot, supportsD3DMetal: flagged || hasD3DMetal(wineRoot))
    }

    func customRuntimes() -> [WineRuntime] {
        let preferences = DecanterPreferences.load(from: paths)
        var result: [WineRuntime] = []
        for var runtime in preferences.customRuntimes {
            guard RuntimeDiscovery.hasWineBinary(runtime.root) else { continue }
            if RuntimeDiscovery.hasD3DMetal(runtime.root) {
                runtime.supportsD3DMetal = true
            }
            result.append(runtime)
        }
        return result
    }

    func platformDefaultRuntimes() -> [WineRuntime] {
        var result: [WineRuntime] = []
        #if os(macOS)
        let gptkRoot = URL(fileURLWithPath: "/usr/local/opt/game-porting-toolkit", isDirectory: true)
        if let gptk = RuntimeDiscovery.inspect(root: gptkRoot, kind: .gptk, name: "Game Porting Toolkit") {
            result.append(gptk)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let appDirectories = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
        ]
        for directory in appDirectories {
            result.append(contentsOf: RuntimeDiscovery.appBundleRuntimes(in: directory))
        }
        for prefix in ["/opt/homebrew", "/usr/local"] {
            let root = URL(fileURLWithPath: prefix, isDirectory: true)
            if let brew = RuntimeDiscovery.homebrewRuntime(prefix: root) {
                result.append(brew)
            }
        }
        #else
        for prefix in ["/usr", "/usr/local"] {
            let root = URL(fileURLWithPath: prefix, isDirectory: true)
            if let system = RuntimeDiscovery.inspect(root: root, kind: .custom, name: "System Wine") {
                result.append(system)
            }
        }
        #endif
        return result
    }

    /// The Wine linked into a Homebrew prefix. When `bin/wine` (or `bin/wine64`) is a link into
    /// an app bundle's `Contents/Resources/wine/bin` — `brew install --cask wine-stable` links
    /// "Wine Stable.app" that way — the runtime is that app's Wine (kind .appBundle, rooted in
    /// the app), so it is not listed twice and the whole Homebrew lib folder is not put on
    /// DYLD_FALLBACK_LIBRARY_PATH.
    static func homebrewRuntime(prefix: URL) -> WineRuntime? {
        let bin = prefix.appendingPathComponent("bin", isDirectory: true)
        for binaryName in ["wine", "wine64"] {
            let link = bin.appendingPathComponent(binaryName)
            guard FileManager.default.isExecutableFile(atPath: link.path) else { continue }
            let target = link.resolvingSymlinksInPath()
            let targetBin = target.deletingLastPathComponent()
            let wineRoot = targetBin.deletingLastPathComponent()
            if targetBin.lastPathComponent == "bin", isAppBundleWineRoot(wineRoot),
               let runtime = inspect(root: wineRoot, kind: .appBundle) {
                return runtime
            }
            break
        }
        return inspect(root: prefix, kind: .homebrew, name: "Wine (Homebrew)")
    }

    /// True for `<X>.app/Contents/Resources/wine`.
    static func isAppBundleWineRoot(_ root: URL) -> Bool {
        let resources = root.deletingLastPathComponent()
        let contents = resources.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        return root.lastPathComponent == "wine" && resources.lastPathComponent == "Resources"
            && contents.lastPathComponent == "Contents" && app.pathExtension.lowercased() == "app"
    }

    static func runtimes(inSearchRoot root: URL) -> [WineRuntime] {
        if root.pathExtension.lowercased() == "app" {
            if let runtime = appBundleRuntime(app: root) {
                return [runtime]
            }
            return []
        }
        if hasWineBinary(root) {
            let kind: RuntimeKind = root.path.lowercased().contains("game-porting-toolkit") ? .gptk : .custom
            if let runtime = inspect(root: root, kind: kind) {
                return [runtime]
            }
            return []
        }
        return appBundleRuntimes(in: root)
    }

    /// Every `*.app` directly inside `directory` that contains `Contents/Resources/wine`.
    static func appBundleRuntimes(in directory: URL) -> [WineRuntime] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: directory,
                                                        includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]) else {
            return []
        }
        var result: [WineRuntime] = []
        let apps = entries
            .filter { $0.pathExtension.lowercased() == "app" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for app in apps {
            if let runtime = appBundleRuntime(app: app) {
                result.append(runtime)
            }
        }
        return result
    }

    static func appBundleRuntime(app: URL) -> WineRuntime? {
        let wineRoot = app
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Resources", isDirectory: true)
            .appendingPathComponent("wine", isDirectory: true)
        let appName = app.deletingPathExtension().lastPathComponent
        return inspect(root: wineRoot, kind: .appBundle, name: appName)
    }

    // MARK: - Helpers

    /// True when `root/bin/wine` or `root/bin/wine64` is an executable regular file (symlinks followed).
    static func hasWineBinary(_ root: URL) -> Bool {
        let fm = FileManager.default
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        for binaryName in ["wine", "wine64"] {
            let path = bin.appendingPathComponent(binaryName).path
            var isDirectory: ObjCBool = false
            if fm.fileExists(atPath: path, isDirectory: &isDirectory),
               !isDirectory.boolValue,
               fm.isExecutableFile(atPath: path) {
                return true
            }
        }
        return false
    }

    static func hasD3DMetal(_ root: URL) -> Bool {
        let framework = root
            .appendingPathComponent("lib", isDirectory: true)
            .appendingPathComponent("external", isDirectory: true)
            .appendingPathComponent("D3DMetal.framework", isDirectory: true)
        return FileManager.default.fileExists(atPath: framework.path)
    }

    /// For `<X>.app/Contents/Resources/wine`, the app's CFBundleShortVersionString.
    static func appBundleVersion(forWineRoot root: URL) -> String? {
        guard root.lastPathComponent == "wine" else { return nil }
        let resources = root.deletingLastPathComponent()
        guard resources.lastPathComponent == "Resources" else { return nil }
        let contents = resources.deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents" else { return nil }
        let plistURL = contents.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any],
              let version = dict["CFBundleShortVersionString"] as? String,
              !version.isEmpty else {
            return nil
        }
        return version
    }

    static func defaultName(forWineRoot root: URL) -> String {
        if root.lastPathComponent == "wine" {
            let contents = root.deletingLastPathComponent().deletingLastPathComponent()
            let app = contents.deletingLastPathComponent()
            if app.pathExtension.lowercased() == "app" {
                return app.deletingPathExtension().lastPathComponent
            }
        }
        return "Wine (\(root.lastPathComponent))"
    }

    static func boolValue(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let number = value as? NSNumber { return number.boolValue }
        return false
    }

    static func kindRank(_ kind: RuntimeKind) -> Int {
        switch kind {
        case .managed: return 0
        case .gptk: return 1
        case .appBundle: return 2
        case .homebrew: return 3
        case .custom: return 4
        }
    }

    /// Numeric comparison of dotted versions: 1 if a > b, -1 if a < b, 0 if equal.
    /// nil sorts below any version.
    static func compareVersions(_ a: String?, _ b: String?) -> Int {
        switch (a, b) {
        case (nil, nil): return 0
        case (nil, _): return -1
        case (_, nil): return 1
        default: break
        }
        let left = numericComponents(a ?? "")
        let right = numericComponents(b ?? "")
        let count = max(left.count, right.count)
        var index = 0
        while index < count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l > r ? 1 : -1 }
            index += 1
        }
        return 0
    }

    static func numericComponents(_ version: String) -> [Int] {
        let parts = version.split(whereSeparator: { !($0.isASCII && $0.isNumber) })
        var numbers: [Int] = []
        for part in parts {
            if let value = Int(part) {
                numbers.append(value)
            }
        }
        return numbers
    }

    static func sortAndDeduplicate(_ runtimes: [WineRuntime]) -> [WineRuntime] {
        var seen = Set<String>()
        var unique: [WineRuntime] = []
        for runtime in runtimes {
            let key = runtime.root.standardizedFileURL.resolvingSymlinksInPath().path
            if seen.insert(key).inserted {
                unique.append(runtime)
            }
        }
        let indexed = Array(unique.enumerated())
        let sorted = indexed.sorted { (lhs: (offset: Int, element: WineRuntime),
                                       rhs: (offset: Int, element: WineRuntime)) -> Bool in
            let lk = kindRank(lhs.element.kind)
            let rk = kindRank(rhs.element.kind)
            if lk != rk { return lk < rk }
            let cmp = compareVersions(lhs.element.version, rhs.element.version)
            if cmp != 0 { return cmp > 0 }
            let ln = lhs.element.name.lowercased()
            let rn = rhs.element.name.lowercased()
            if ln != rn { return ln < rn }
            return lhs.offset < rhs.offset
        }
        return sorted.map { $0.element }
    }
}
