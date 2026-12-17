import Foundation

public struct DiscoveredProgram: Hashable, Identifiable, Sendable {
    public var id: String { windowsPath.lowercased() }
    /// Shortcut name or exe name without extension.
    public var name: String
    /// "C:\\..."
    public var windowsPath: String
    public var hostURL: URL
    public var source: Source

    public enum Source: String, Sendable { case startMenu, programFiles }

    public init(name: String, windowsPath: String, hostURL: URL, source: Source) {
        self.name = name
        self.windowsPath = windowsPath
        self.hostURL = hostURL
        self.source = source
    }
}

/// Finds installed Windows programs inside a bottle. Never runs anything; only reads files.
public struct ProgramScanner: Sendable {
    /// Maximum folder depth walked below a Start Menu "Programs" folder.
    static let startMenuMaxDepth = 8
    /// Maximum folder depth below "Program Files" (file at depth 3 = PF/vendor/app/x.exe).
    static let programFilesMaxDepth = 3
    /// Upper bound on shortcuts inspected per bottle (protects against pathological prefixes).
    static let maxShortcuts = 2000
    /// Upper bound on folder entries looked at per walk (a prefix is attacker-controlled; it can
    /// hold millions of files).
    static let maxEntriesWalked = 50_000

    /// Wine's own placeholder folders under Program Files; their .exe files are Wine builtins.
    static let ignoredProgramFilesFolders: Set<String> = [
        "common files", "internet explorer", "windows media player", "windows nt",
        "windowspowershell", "microsoft.net",
    ]

    public init() {}

    public func scan(bottle: Bottle) -> [DiscoveredProgram] {
        // drive_c (or the prefix) swapped for a link: list nothing until it is sealed again.
        guard ProgramScanner.isRealDirectory(bottle.prefixURL), ProgramScanner.isRealDirectory(bottle.driveC) else {
            return []
        }
        let mapper = PathMapper(prefix: bottle.prefixURL)
        var byID: [String: DiscoveredProgram] = [:]

        for program in startMenuPrograms(bottle: bottle, mapper: mapper) where byID[program.id] == nil {
            byID[program.id] = program
        }
        for program in programFilesPrograms(bottle: bottle, mapper: mapper) where byID[program.id] == nil {
            byID[program.id] = program
        }

        return byID.values.sorted { a, b in
            let left = a.name.lowercased()
            let right = b.name.lowercased()
            if left != right { return left < right }
            return a.id < b.id
        }
    }

    // MARK: - Exclusions

    /// True for installer/uninstaller/helper executables that should not be listed.
    static func isExcluded(fileName: String) -> Bool {
        let lower = fileName.lowercased()
        if lower.hasPrefix("unins") || lower.hasPrefix("uninstall") { return true }
        if lower.hasPrefix("vcredist") || lower.hasPrefix("dxsetup") { return true }
        for fragment in ["setup", "crash", "update", "helper"] where lower.contains(fragment) {
            return true
        }
        return false
    }

    static func isExe(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "exe"
    }

    // MARK: - Start Menu

    /// Every Start Menu "Programs" folder in the prefix.
    func startMenuFolders(driveC: URL) -> [URL] {
        let fm = FileManager.default
        let tail = "Microsoft/Windows/Start Menu/Programs"
        var folders: [URL] = [
            driveC.appendingPathComponent("ProgramData", isDirectory: true)
                .appendingPathComponent(tail, isDirectory: true),
        ]
        let users = driveC.appendingPathComponent("users", isDirectory: true)
        guard ProgramScanner.isRealDirectory(driveC), ProgramScanner.isRealDirectory(users) else {
            return [driveC.appendingPathComponent("ProgramData", isDirectory: true)
                .appendingPathComponent(tail, isDirectory: true)].filter { ProgramScanner.isRealDirectory($0) }
        }
        let userNames = (try? fm.contentsOfDirectory(atPath: users.path)) ?? []
        for user in userNames.sorted() {
            folders.append(users.appendingPathComponent(user, isDirectory: true)
                .appendingPathComponent("AppData/Roaming", isDirectory: true)
                .appendingPathComponent(tail, isDirectory: true))
        }
        return folders.filter { ProgramScanner.isRealDirectory($0) }
    }

    func startMenuPrograms(bottle: Bottle, mapper: PathMapper) -> [DiscoveredProgram] {
        var links: [URL] = []
        var budget = ProgramScanner.maxEntriesWalked
        for folder in startMenuFolders(driveC: bottle.driveC) {
            ProgramScanner.walk(folder, depth: 0, maxDepth: ProgramScanner.startMenuMaxDepth,
                                budget: &budget) { file in
                if file.pathExtension.lowercased() == "lnk" && links.count < ProgramScanner.maxShortcuts {
                    links.append(file)
                }
            }
        }

        var result: [DiscoveredProgram] = []
        for link in links {
            guard let shortcut = try? ShellLink(url: link),
                  let target = shortcut.targetPath else { continue }
            guard let resolved = resolveTarget(target, linkURL: link, mapper: mapper) else { continue }
            let hostURL = resolved.hostURL
            guard ProgramScanner.isExe(hostURL),
                  !ProgramScanner.isExcluded(fileName: hostURL.lastPathComponent),
                  ProgramScanner.isRegularFile(hostURL),
                  ProgramScanner.isOnDriveC(hostURL, bottle: bottle) else { continue }
            let name = link.deletingPathExtension().lastPathComponent
            result.append(DiscoveredProgram(name: name.isEmpty ? hostURL.deletingPathExtension().lastPathComponent : name,
                                            windowsPath: resolved.windowsPath,
                                            hostURL: hostURL,
                                            source: .startMenu))
        }
        return result
    }

    /// True when `url`, with every link resolved, is inside the bottle's drive_c. A shortcut
    /// (written by a program in the bottle) can point anywhere — `..\\..\\..\\private\\tmp\\x.exe`,
    /// a drive letter mapped somewhere else, a link to a private file — and whatever is listed
    /// here can later be launched; so only programs really on drive C: are listed.
    static func isOnDriveC(_ url: URL, bottle: Bottle) -> Bool {
        SafePath.isInside(url, root: bottle.driveC)
    }

    /// Maps a shortcut target to a host file and a Windows path. Absolute Windows paths go
    /// through PathMapper; relative paths are resolved against the shortcut's folder.
    /// Callers must still check `isOnDriveC`.
    func resolveTarget(_ target: String, linkURL: URL, mapper: PathMapper) -> (hostURL: URL, windowsPath: String)? {
        let scalars = Array(target.unicodeScalars)
        let isAbsoluteWindows = scalars.count >= 3 && scalars[1] == ":"
            && (scalars[2] == "\\" || scalars[2] == "/")
        if isAbsoluteWindows {
            guard let host = mapper.hostURL(forWindowsPath: target) else { return nil }
            return (host, mapper.windowsPath(forHostURL: host))
        }
        // Relative path such as "..\..\Program Files\App\app.exe".
        if target.hasPrefix("\\") || target.hasPrefix("/") || target.contains(":") { return nil }
        let posix = target.replacingOccurrences(of: "\\", with: "/")
        let base = linkURL.deletingLastPathComponent().path
        let host = URL(fileURLWithPath: PathMapper.normalize(base + "/" + posix))
        return (host, mapper.windowsPath(forHostURL: host))
    }

    // MARK: - Program Files

    func programFilesPrograms(bottle: Bottle, mapper: PathMapper) -> [DiscoveredProgram] {
        var result: [DiscoveredProgram] = []
        for folderName in ["Program Files", "Program Files (x86)"] {
            let root = bottle.driveC.appendingPathComponent(folderName, isDirectory: true)
            guard ProgramScanner.isRealDirectory(root),
                  ProgramScanner.isOnDriveC(root, bottle: bottle) else { continue }
            var budget = ProgramScanner.maxEntriesWalked
            let topLevel = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
            for entry in topLevel.sorted().prefix(ProgramScanner.maxEntriesWalked) {
                let url = root.appendingPathComponent(entry)
                if ProgramScanner.isRealDirectory(url) {
                    if ProgramScanner.ignoredProgramFilesFolders.contains(entry.lowercased()) { continue }
                    // url is at depth 1; files inside it are at depth 2.
                    ProgramScanner.walk(url, depth: 2, maxDepth: ProgramScanner.programFilesMaxDepth,
                                        budget: &budget) { file in
                        if let program = ProgramScanner.programFile(file, mapper: mapper) {
                            result.append(program)
                        }
                    }
                } else if ProgramScanner.isPlainFile(url), let program = ProgramScanner.programFile(url, mapper: mapper) {
                    result.append(program)
                }
            }
        }
        return result
    }

    static func programFile(_ url: URL, mapper: PathMapper) -> DiscoveredProgram? {
        guard isExe(url), !isExcluded(fileName: url.lastPathComponent), isRegularFile(url) else {
            return nil
        }
        return DiscoveredProgram(name: url.deletingPathExtension().lastPathComponent,
                                 windowsPath: mapper.windowsPath(forHostURL: url),
                                 hostURL: url,
                                 source: .programFiles)
    }

    // MARK: - File system helpers

    /// Calls `visit` for every regular file (not a link, FIFO or device) in `directory` (files at
    /// `depth`) and recurses into real (non-symlinked) subdirectories while `depth < maxDepth`.
    /// Symlinked folders are never followed: Wine links users' Documents/Desktop to the Mac home
    /// folder. Stops once `budget` entries have been looked at.
    static func walk(_ directory: URL, depth: Int, maxDepth: Int, budget: inout Int, visit: (URL) -> Void) {
        guard budget > 0 else { return }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for entry in entries.sorted() {
            budget -= 1
            guard budget >= 0 else { return }
            let url = directory.appendingPathComponent(entry)
            if isRealDirectory(url) {
                if depth < maxDepth {
                    walk(url, depth: depth + 1, maxDepth: maxDepth, budget: &budget, visit: visit)
                }
            } else if isPlainFile(url) {
                visit(url)
            }
        }
    }

    /// Unlimited-budget variant of `walk` (tests).
    static func walk(_ directory: URL, depth: Int, maxDepth: Int, visit: (URL) -> Void) {
        var budget = maxEntriesWalked
        walk(directory, depth: depth, maxDepth: maxDepth, budget: &budget, visit: visit)
    }

    /// A regular file itself (lstat: not a link, folder, FIFO, device or socket).
    static func isPlainFile(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    }

    static func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) != nil
    }

    /// A directory that is not itself a symbolic link.
    static func isRealDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
        return isDirectory.boolValue && !isSymlink(url)
    }

    static func isSymlinkedDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return false }
        return isDirectory.boolValue
    }

    /// A regular file, following links (a link to a file inside drive_c is fine; callers check
    /// where it leads with `isOnDriveC`). FIFOs and devices are not regular files.
    static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return false }
        return (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    }
}
