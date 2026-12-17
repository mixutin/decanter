import Foundation

/// Sets up a bottle from a `Recipe`.
public struct RecipeRunner: Sendable {
    public let store: BottleStore
    public let launcher: WineLauncher
    public let winetricks: Winetricks
    let downloader: Downloader

    public init(store: BottleStore, launcher: WineLauncher, winetricks: Winetricks,
                downloader: Downloader = Downloader()) {
        self.store = store
        self.launcher = launcher
        self.winetricks = winetricks
        self.downloader = downloader
    }

    /// Creates (or reuses, if `existing` is given) a bottle, initializes the prefix, applies
    /// settings, runs winetricks verbs, downloads and runs the installer (waits), pins launchPath
    /// if it exists afterwards, saves and returns the bottle. Reports human-readable steps.
    public func run(_ recipe: Recipe, bottleName: String, existing: Bottle? = nil,
                    status: (@Sendable (String) -> Void)? = nil) async throws -> Bottle {
        try recipe.validate()

        var bottle: Bottle
        if let existing = existing {
            bottle = existing
            status?("Using bottle “\(bottle.name)”")
        } else {
            status?("Creating bottle “\(bottleName)”")
            bottle = try store.create(name: bottleName, settings: recipe.settings ?? BottleSettings())
        }

        if bottle.isInitialized {
            status?("Applying bottle settings")
            try await launcher.applySettings(bottle)
        } else {
            status?("Initializing Windows environment (this can take a minute)")
            try await launcher.initializePrefix(bottle)
        }

        if !recipe.winetricks.isEmpty {
            status?("Installing components: \(recipe.winetricks.joined(separator: ", "))")
            let result = try await winetricks.run(verbs: recipe.winetricks, in: bottle)
            guard result.status == 0 else {
                throw DecanterError.processFailed(
                    command: "winetricks -q " + recipe.winetricks.joined(separator: " "),
                    status: result.status, output: result.output)
            }
        }

        if let installer = recipe.installer {
            // Inside the bottle's drive C:, so the installer is reachable as C:\... even when
            // the bottle has no Z: drive (isolated from Mac files).
            let folder = WineLauncher.stagingFolder(for: bottle).appendingPathComponent(
                RecipeRunner.folderName(for: recipe.id), isDirectory: true)
            let file = folder.appendingPathComponent(RecipeRunner.safeFileName(installer.fileName))
            status?("Downloading \(installer.fileName)")
            // Download outside the bottle (programs in the bottle cannot touch Decanter's
            // Downloads folder), then copy into the prefix through SafePath so a link planted in
            // the prefix cannot redirect the write.
            try store.paths.ensureDirectories()
            let download = store.paths.downloadsRoot.appendingPathComponent(
                "\(UUID().uuidString)-\(RecipeRunner.safeFileName(installer.fileName))")
            defer { try? FileManager.default.removeItem(at: download) }
            try await downloader.download(from: installer.url, to: download,
                                          expectedSHA256: installer.sha256, progress: nil)
            try launcher.sealIfNeeded(bottle)
            try SafePath.replaceItem(at: file, withCopyOf: download, inside: bottle.url)

            status?("Running the \(recipe.name) installer")
            let result = try await launcher.runAndWait(bottle: bottle, program: file.path,
                                                       arguments: installer.arguments)
            if result.status != 0 && !launchPathExists(recipe, in: bottle) {
                throw DecanterError.processFailed(command: "\(installer.fileName) installer",
                                                  status: result.status, output: result.output)
            }
            // The installer is no longer needed once it has run. Never follows a link the
            // installer may have left in its place.
            SafePath.removeItem(file, inside: bottle.prefixURL)
            SafePath.removeItem(folder, inside: bottle.prefixURL)
        } else if let notes = recipe.notes {
            status?(notes)
        }

        if let launchPath = recipe.launchPath {
            if launchPathExists(recipe, in: bottle) {
                let alreadyPinned = bottle.programs.contains {
                    $0.windowsPath.lowercased() == launchPath.lowercased()
                }
                if !alreadyPinned {
                    bottle.programs.append(PinnedProgram(name: recipe.name, windowsPath: launchPath))
                }
                status?("Pinned \(recipe.name)")
            } else {
                status?("\(recipe.name) was not found at \(launchPath); nothing pinned")
            }
        }

        try store.save(bottle)
        status?("Done")
        return bottle
    }

    /// Download folder name for a recipe id: [A-Za-z0-9_-] kept, anything else becomes "-".
    static func folderName(for id: String) -> String {
        var out = ""
        for c in id.unicodeScalars {
            switch c {
            case "A"..."Z", "a"..."z", "0"..."9", "_", "-": out.unicodeScalars.append(c)
            default: out += "-"
            }
        }
        return out.isEmpty ? "recipe" : out
    }

    /// The installer's file name as a single path component ("/" and leading dots replaced).
    static func safeFileName(_ name: String) -> String {
        var out = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\0", with: "")
        while out.hasPrefix(".") { out.removeFirst() }
        return out.isEmpty ? "installer.exe" : out
    }

    /// True when the recipe's launchPath maps to an existing file inside the bottle.
    func launchPathExists(_ recipe: Recipe, in bottle: Bottle) -> Bool {
        guard let launchPath = recipe.launchPath,
              let host = PathMapper(prefix: bottle.prefixURL).hostURL(forWindowsPath: launchPath) else {
            return false
        }
        return FileManager.default.fileExists(atPath: host.path)
    }
}
