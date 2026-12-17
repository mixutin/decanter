import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers
import DecanterCore

/// An error or notice shown in the main window's or the Settings window's alert.
struct AppAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
    /// Shown by the Settings window instead of the main window (decided when it is raised).
    var inSettings = false
}

/// A program the user asked to run from outside a bottle, waiting for confirmation.
struct PendingLaunch: Identifiable {
    let id = UUID()
    var bottleID: UUID
    var url: URL
    /// True when macOS marked the file as downloaded from the internet.
    var isQuarantined: Bool
}

/// The sheets shown over the main window. Only one can be visible at a time.
enum ActiveSheet: Identifiable {
    case newBottle
    case rename(Bottle)
    case duplicate(Bottle)
    case winetricks(UUID)
    case openFiles([URL])
    case firstRun

    var id: String {
        switch self {
        case .newBottle: return "newBottle"
        case .rename(let b): return "rename-\(b.id.uuidString)"
        case .duplicate(let b): return "duplicate-\(b.id.uuidString)"
        case .winetricks(let id): return "winetricks-\(id.uuidString)"
        case .openFiles: return "openFiles"
        case .firstRun: return "firstRun"
        }
    }
}

/// A log file of one bottle.
struct LogEntry: Identifiable, Hashable {
    var id: URL { url }
    var url: URL
    var name: String
    var modified: Date
    var size: Int64
}

/// The only owner of Decanter's core services in the app. All UI state lives here.
@MainActor
final class AppModel: ObservableObject {
    // MARK: Services

    let paths: DecanterPaths
    let store: BottleStore
    let discovery: RuntimeDiscovery
    let launcher: WineLauncher
    let winetricks: Winetricks
    let catalog: RuntimeCatalog
    let installer: RuntimeInstaller
    let scanner = ProgramScanner()
    let recipes: [Recipe]

    // MARK: Published state

    @Published private(set) var bottles: [Bottle] = []
    @Published var selectedBottleID: UUID?
    @Published private(set) var runtimes: [WineRuntime] = []
    @Published private(set) var defaultRuntimeID: String?

    @Published private(set) var releases: [RuntimeRelease] = []
    @Published private(set) var isLoadingReleases = false
    @Published private(set) var releasesError: String?
    /// Release id → download/install progress (0...1). Present while installing.
    @Published private(set) var installProgress: [String: Double] = [:]

    /// Bottle id → programs found by ProgramScanner.
    @Published private(set) var discoveredPrograms: [UUID: [DiscoveredProgram]] = [:]
    @Published private(set) var scanningBottles: Set<UUID> = []
    /// Bottle id → what Decanter is doing in it right now.
    @Published private(set) var bottleActivity: [UUID: String] = [:]
    /// Bottle id → number of processes Decanter started that are still running.
    @Published private(set) var runningCounts: [UUID: Int] = [:]
    /// Progress text of a recipe run (shown in the create-bottle sheet).
    @Published private(set) var recipeStatus: String?
    @Published private(set) var isCreatingBottle = false

    @Published var alert: AppAlert?
    @Published var sheet: ActiveSheet?
    @Published var pendingLaunch: PendingLaunch?
    @Published var showRunImporter = false

    /// Ask before running programs that come from outside a bottle (Run…, drag and drop, Finder).
    @Published var confirmExternalLaunches: Bool {
        didSet { UserDefaults.standard.set(confirmExternalLaunches, forKey: AppModel.confirmKey) }
    }
    static let confirmKey = "confirmExternalLaunches"

    private var didCheckFirstRun = false

    init(paths: DecanterPaths = .default) {
        self.paths = paths
        if UserDefaults.standard.object(forKey: AppModel.confirmKey) == nil {
            self.confirmExternalLaunches = true
        } else {
            self.confirmExternalLaunches = UserDefaults.standard.bool(forKey: AppModel.confirmKey)
        }
        let store = BottleStore(paths: paths)
        let discovery = RuntimeDiscovery(paths: paths)
        let launcher = WineLauncher(store: store, discovery: discovery)
        self.store = store
        self.discovery = discovery
        self.launcher = launcher
        self.winetricks = Winetricks(paths: paths, launcher: launcher)
        self.catalog = RuntimeCatalog()
        self.installer = RuntimeInstaller(paths: paths)
        self.recipes = AppModel.loadRecipes()
        do {
            try paths.ensureDirectories()
        } catch {
            alert = AppAlert(title: "Could not create Decanter’s data folder",
                             message: error.localizedDescription)
        }
        reloadBottles()
        reloadRuntimes()
    }

    // MARK: - Recipes

    /// The bundled installer recipes (compiled into DecanterCore; no resource bundle needed).
    nonisolated static func loadRecipes() -> [Recipe] {
        Recipe.bundled()
    }

    // MARK: - Derived values

    var selectedBottle: Bottle? {
        guard let id = selectedBottleID else { return nil }
        return bottles.first(where: { $0.id == id })
    }

    func bottle(id: UUID) -> Bottle? {
        bottles.first(where: { $0.id == id })
    }

    /// File types Decanter can run.
    static let runnableExtensions: [String] = ["exe", "msi", "bat", "cmd", "lnk"]

    static var runnableContentTypes: [UTType] {
        var types: [UTType] = []
        for ext in ["exe", "msi", "bat", "lnk"] {
            let type = UTType(filenameExtension: ext) ?? .data
            if !types.contains(type) { types.append(type) }
        }
        return types
    }

    static func isRunnable(_ url: URL) -> Bool {
        runnableExtensions.contains(url.pathExtension.lowercased())
    }

    func runtimeName(for bottle: Bottle) -> String {
        if let id = bottle.runtimeID, !id.isEmpty {
            if let runtime = runtimes.first(where: { $0.id == id }) {
                return runtime.name
            }
            return "Missing runtime (\(id))"
        }
        if let runtime = defaultRuntime {
            return "Default (\(runtime.name))"
        }
        return "No runtime installed"
    }

    var defaultRuntime: WineRuntime? {
        if let id = defaultRuntimeID, let match = runtimes.first(where: { $0.id == id }) {
            return match
        }
        return runtimes.first
    }

    func isRunning(_ bottle: Bottle) -> Bool {
        (runningCounts[bottle.id] ?? 0) > 0
    }

    // MARK: - Errors

    func show(_ error: Error, title: String = "Something went wrong") {
        show(title: title, message: error.localizedDescription)
    }

    func show(title: String, message: String) {
        alert = AppAlert(title: title, message: message, inSettings: alertBelongsInSettings)
    }

    /// Window bookkeeping (set by the views) so an alert appears in the window the user is
    /// looking at: Settings when it is the key window, or when it is the only window open.
    var settingsWindowIsOpen = false
    var settingsWindowIsKey = false
    var mainWindowIsOpen = false

    private var alertBelongsInSettings: Bool {
        settingsWindowIsOpen && (settingsWindowIsKey || !mainWindowIsOpen)
    }

    // MARK: - Loading

    func reloadBottles() {
        do {
            bottles = try store.list()
        } catch {
            bottles = []
            show(error, title: "Could not read bottles")
        }
        if let id = selectedBottleID, !bottles.contains(where: { $0.id == id }) {
            selectedBottleID = nil
        }
        if selectedBottleID == nil {
            selectedBottleID = bottles.first?.id
        }
    }

    func reloadRuntimes() {
        runtimes = discovery.discover()
        defaultRuntimeID = DecanterPreferences.load(from: paths).defaultRuntimeID
    }

    /// Shows the first-run sheet once per launch when no Wine runtime exists.
    func checkFirstRun() {
        guard !didCheckFirstRun else { return }
        didCheckFirstRun = true
        if runtimes.isEmpty && sheet == nil {
            sheet = .firstRun
        }
    }

    private func replace(_ bottle: Bottle) {
        if let index = bottles.firstIndex(where: { $0.id == bottle.id }) {
            bottles[index] = bottle
        } else {
            reloadBottles()
        }
    }

    private func setActivity(_ text: String?, for id: UUID) {
        if let text = text {
            bottleActivity[id] = text
        } else {
            bottleActivity.removeValue(forKey: id)
        }
    }

    // MARK: - Bottles

    /// Creates a bottle, then initializes it (or runs a recipe in it).
    func createBottle(name: String, runtimeID: String?, settings: BottleSettings,
                      recipe: Recipe?, completion: @escaping @MainActor (Bool) -> Void) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var bottleSettings: BottleSettings = recipe?.settings ?? settings
        // The security choices made in the sheet win over a recipe's settings.
        bottleSettings.isolation = settings.isolation
        bottleSettings.networkAccess = settings.networkAccess
        bottleSettings.sharedFolders = settings.sharedFolders
        bottleSettings.clipboardAccess = settings.clipboardAccess
        let created: Bottle
        do {
            created = try store.create(name: trimmed, runtimeID: runtimeID, settings: bottleSettings)
        } catch {
            show(error, title: "Could not create the bottle")
            completion(false)
            return
        }
        reloadBottles()
        selectedBottleID = created.id

        guard let recipe = recipe else {
            completion(true)
            initialize(created)
            return
        }

        isCreatingBottle = true
        recipeStatus = "Starting…"
        setActivity("Setting up \(recipe.name)…", for: created.id)
        let runner = RecipeRunner(store: store, launcher: launcher, winetricks: winetricks)
        Task {
            do {
                let result = try await runner.run(recipe, bottleName: created.name, existing: created,
                                                  status: { [weak self] text in
                    Task { @MainActor in self?.recipeStatus = text }
                })
                self.replace(result)
                self.isCreatingBottle = false
                self.recipeStatus = nil
                self.setActivity(nil, for: created.id)
                self.rescanPrograms(for: result)
                completion(true)
            } catch {
                self.isCreatingBottle = false
                self.recipeStatus = nil
                self.setActivity(nil, for: created.id)
                self.reloadBottles()
                self.show(error, title: "\(recipe.name) setup failed")
                completion(false)
            }
        }
    }

    /// Runs `wineboot --init` and applies settings.
    func initialize(_ bottle: Bottle) {
        guard bottleActivity[bottle.id] == nil else { return }
        setActivity("Preparing Windows environment…", for: bottle.id)
        let launcher = self.launcher
        Task {
            do {
                try await launcher.initializePrefix(bottle)
                self.setActivity(nil, for: bottle.id)
                self.reloadBottles()
                self.rescanPrograms(for: bottle)
            } catch {
                self.setActivity(nil, for: bottle.id)
                self.show(error, title: "Could not initialize “\(bottle.name)”")
            }
        }
    }

    func rename(_ bottle: Bottle, to newName: String) {
        do {
            let renamed = try store.rename(bottle, to: newName.trimmingCharacters(in: .whitespacesAndNewlines))
            replace(renamed)
            reloadBottles()
        } catch {
            show(error, title: "Could not rename the bottle")
        }
    }

    func duplicate(_ bottle: Bottle, as newName: String) {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        setActivity("Duplicating…", for: bottle.id)
        let store = self.store
        let launcher = self.launcher
        Task {
            do {
                // Stop the bottle first: running programs could change the prefix while it is copied.
                try? await launcher.killAll(in: bottle)
                self.runningCounts[bottle.id] = 0
                let copy = try await Task.detached(priority: .userInitiated) { () throws -> Bottle in
                    let copy = try store.duplicate(bottle, as: name)
                    try launcher.sealIfNeeded(copy)
                    return copy
                }.value
                self.setActivity(nil, for: bottle.id)
                self.reloadBottles()
                self.selectedBottleID = copy.id
            } catch {
                self.setActivity(nil, for: bottle.id)
                self.show(error, title: "Could not duplicate “\(bottle.name)”")
            }
        }
    }

    func delete(_ bottle: Bottle) {
        let launcher = self.launcher
        let store = self.store
        setActivity("Deleting…", for: bottle.id)
        Task {
            // Stop anything still running in the bottle first; ignore failures (e.g. no runtime).
            try? await launcher.killAll(in: bottle)
            do {
                try await Task.detached(priority: .userInitiated) {
                    try store.delete(bottle)
                }.value
                self.setActivity(nil, for: bottle.id)
                self.runningCounts.removeValue(forKey: bottle.id)
                self.discoveredPrograms.removeValue(forKey: bottle.id)
                if self.selectedBottleID == bottle.id { self.selectedBottleID = nil }
                self.reloadBottles()
            } catch {
                self.setActivity(nil, for: bottle.id)
                self.show(error, title: "Could not delete “\(bottle.name)”")
            }
        }
    }

    func revealInFinder(_ bottle: Bottle) {
        NSWorkspace.shared.activateFileViewerSelecting([bottle.url])
    }

    /// Shows drive C: in a Finder window. Never `NSWorkspace.open`: a program in the bottle can
    /// swap drive_c for a link to an app bundle it wrote, and LaunchServices would launch that app
    /// outside the sandbox. The prefix is sealed first (a link there is replaced), and the folder is
    /// only revealed when it is a real folder.
    func openDriveC(_ bottle: Bottle) {
        try? launcher.sealIfNeeded(bottle)
        let driveC = bottle.driveC
        if SafePath.isRealDirectory(driveC) && SafePath.isRealDirectory(bottle.prefixURL) {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: driveC.path)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([bottle.url])
        }
    }

    func killAll(in bottle: Bottle) {
        let launcher = self.launcher
        Task {
            do {
                try await launcher.killAll(in: bottle)
                self.runningCounts[bottle.id] = 0
            } catch {
                self.show(error, title: "Could not stop programs in “\(bottle.name)”")
            }
        }
    }

    /// Saves settings and runtime choice, then re-applies registry settings when the prefix exists.
    /// When the isolation level changed, running programs are stopped (they keep the level they
    /// were started with) and the prefix is sealed, or for `.open` drive Z: is restored.
    func saveSettings(_ settings: BottleSettings, runtimeID: String?, for bottleID: UUID) {
        guard var bottle = self.bottle(id: bottleID) else { return }
        let previous = bottle.settings
        bottle.settings = settings
        bottle.runtimeID = runtimeID
        do {
            try store.save(bottle)
        } catch {
            show(error, title: "Could not save settings")
            return
        }
        replace(bottle)
        let isolationChanged = previous.isolation != settings.isolation
        if isolationChanged {
            // A Mac shortcut keeps the isolation it was made with (a sealed or open bottle's
            // shortcut runs Wine without the sandbox): remove the bottle's shortcuts.
            let removed = ShortcutBuilder.removeShortcuts(forBottleID: bottle.id)
            if !removed.isEmpty {
                show(title: "Mac shortcuts removed",
                     message: "The isolation of “\(bottle.name)” changed, so its \(removed.count) Mac shortcut(s) in ~/Applications/Decanter were removed. Create them again from the Programs list.")
            }
        }
        guard bottle.isInitialized else { return }
        setActivity(isolationChanged ? "Applying isolation…" : "Applying settings…", for: bottle.id)
        let launcher = self.launcher
        let saved = bottle
        Task {
            if isolationChanged {
                try? await launcher.killAll(in: saved)
                self.runningCounts[saved.id] = 0
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try AppModel.applyIsolationLevel(to: saved, launcher: launcher)
                    }.value
                } catch {
                    self.show(error, title: "Could not change the isolation of “\(saved.name)”")
                }
            }
            do {
                try await launcher.applySettings(saved)
                self.setActivity(nil, for: saved.id)
            } catch {
                self.setActivity(nil, for: saved.id)
                self.show(error, title: "Settings were saved but could not be applied")
            }
            self.objectWillChange.send()
        }
    }

    /// A free bottle name based on `base` ("Setup", "Setup 2", …).
    func suggestedBottleName(base: String) -> String {
        var cleaned = base.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." { cleaned = "Bottle" }
        if cleaned.count > 56 { cleaned = String(cleaned.prefix(56)) }
        let taken = Set(bottles.map { $0.name.lowercased() })
        if !taken.contains(cleaned.lowercased()) { return cleaned }
        var n = 2
        while taken.contains("\(cleaned) \(n)".lowercased()) { n += 1 }
        return "\(cleaned) \(n)"
    }

    // MARK: - Isolation

    /// Result of "Check isolation" for one bottle.
    struct IsolationCheck: Sendable {
        var level: IsolationLevel
        /// nil when the prefix has not been set up yet.
        var prefixProblems: [String]?
        var sandboxAvailable: Bool
        var checked: Date

        /// Everything that keeps the bottle from being contained as its level promises.
        var problems: [String] {
            var result: [String] = []
            switch level {
            case .open:
                result.append("The bottle is open: its programs can read and change your Mac’s files.")
            case .sealed:
                result.append("The bottle is sealed but not sandboxed by macOS.")
            case .sandboxed:
                if !sandboxAvailable {
                    result.append("The macOS sandbox (/usr/bin/sandbox-exec) is not available on this Mac.")
                }
            }
            if level != .open, let prefixProblems {
                result.append(contentsOf: prefixProblems)
            }
            return result
        }
    }

    /// Audits the bottle's prefix (off the main thread).
    func checkIsolation(_ bottle: Bottle) async -> IsolationCheck {
        let prefix = bottle.prefixURL
        let level = bottle.settings.isolation
        let problems: [String]? = await Task.detached(priority: .userInitiated) { () -> [String]? in
            guard FileManager.default.fileExists(atPath: prefix.path) else { return nil }
            return PrefixSealer.audit(prefix: prefix)
        }.value
        return IsolationCheck(level: level, prefixProblems: problems,
                              sandboxAvailable: SandboxProfile.isSupported, checked: Date())
    }

    /// Seals the prefix for `.sandboxed` / `.sealed`; for `.open` re-creates drive Z: (→ "/") and
    /// lets Wine's next prefix update re-create the links to the Mac folders, as stock Wine has it.
    nonisolated static func applyIsolationLevel(to bottle: Bottle, launcher: WineLauncher) throws {
        let fm = FileManager.default
        let prefix = bottle.prefixURL
        guard fm.fileExists(atPath: prefix.path) else { return }
        if bottle.settings.isolation != .open {
            try launcher.sealIfNeeded(bottle)
            return
        }
        let dosdevices = prefix.appendingPathComponent("dosdevices", isDirectory: true)
        let zLink = dosdevices.appendingPathComponent("z:")
        if fm.fileExists(atPath: dosdevices.path), (try? fm.attributesOfItem(atPath: zLink.path)) == nil {
            try fm.createSymbolicLink(atPath: zLink.path, withDestinationPath: "/")
        }
        let flag = prefix.appendingPathComponent(".update-timestamp")
        if let data = try? Data(contentsOf: flag),
           String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "disable" {
            try? fm.removeItem(at: flag)
        }
    }

    // MARK: - Running programs

    private func trackRunning(_ process: Process, in bottleID: UUID) {
        runningCounts[bottleID, default: 0] += 1
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self = self else { return }
                let current = self.runningCounts[bottleID] ?? 0
                let remaining = max(0, current - 1)
                self.runningCounts[bottleID] = remaining
                // An installer may have added Start Menu / Program Files entries.
                if remaining == 0, let bottle = self.bottle(id: bottleID) {
                    self.rescanPrograms(for: bottle)
                }
            }
        }
        if !process.isRunning {
            // Exited before the handler was installed.
            runningCounts[bottleID] = max(0, (runningCounts[bottleID] ?? 1) - 1)
        }
    }

    /// Entry point for files from Run…, drag and drop and Finder: asks first when configured.
    func requestLaunch(_ url: URL, in bottle: Bottle) {
        guard AppModel.isRunnable(url) else {
            show(title: "Can’t run “\(url.lastPathComponent)”",
                 message: "Decanter runs Windows programs: .exe, .msi, .bat, .cmd and .lnk files.")
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            show(title: "File not found", message: url.path)
            return
        }
        let quarantined = AppModel.isQuarantined(url)
        if confirmExternalLaunches || quarantined {
            pendingLaunch = PendingLaunch(bottleID: bottle.id, url: url, isQuarantined: quarantined)
        } else {
            launchExternal(url, in: bottle)
        }
    }

    func confirmPendingLaunch() {
        guard let pending = pendingLaunch else { return }
        pendingLaunch = nil
        guard let bottle = self.bottle(id: pending.bottleID) else { return }
        launchExternal(pending.url, in: bottle)
    }

    /// True when the file carries macOS's "downloaded from the internet" marker.
    nonisolated static func isQuarantined(_ url: URL) -> Bool {
        let size = url.withUnsafeFileSystemRepresentation { path -> Int in
            guard let path = path else { return -1 }
            return getxattr(path, "com.apple.quarantine", nil, 0, 0, 0)
        }
        return size >= 0
    }

    /// Runs a file from outside the bottle. In a sealed or sandboxed bottle WineLauncher first copies it
    /// into C:\users\Public\Downloads\Decanter, because Wine cannot see the Mac disk there.
    private func launchExternal(_ url: URL, in bottle: Bottle) {
        launch(program: url.path, arguments: [], environment: [:], in: bottle,
               displayName: url.deletingPathExtension().lastPathComponent)
    }

    func launch(_ pinned: PinnedProgram, in bottle: Bottle) {
        launch(program: pinned.windowsPath, arguments: pinned.arguments,
               environment: pinned.environment, in: bottle, displayName: pinned.name)
    }

    func launch(_ discovered: DiscoveredProgram, in bottle: Bottle) {
        // By its Windows path: re-resolved after sealing and required to stay on drive C:, never
        // a cached Mac path (which a shortcut in the bottle could have pointed anywhere).
        launch(program: discovered.windowsPath, arguments: [], environment: [:], in: bottle,
               displayName: discovered.name)
    }

    private func launch(program: String, arguments: [String], environment: [String: String],
                        in bottle: Bottle, displayName: String) {
        let launcher = self.launcher
        let needsInit = !bottle.isInitialized
        if needsInit { setActivity("Preparing Windows environment…", for: bottle.id) }
        Task {
            do {
                let process = try await launcher.launch(bottle: bottle, program: program,
                                                        arguments: arguments, environment: environment)
                if needsInit { self.setActivity(nil, for: bottle.id) }
                self.trackRunning(process, in: bottle.id)
            } catch {
                if needsInit { self.setActivity(nil, for: bottle.id) }
                self.show(error, title: "Could not start “\(displayName)”")
            }
        }
    }

    func openTool(_ tool: WineTool, in bottle: Bottle) {
        let launcher = self.launcher
        let needsInit = !bottle.isInitialized
        if needsInit { setActivity("Preparing Windows environment…", for: bottle.id) }
        Task {
            do {
                let process = try await launcher.openTool(tool, in: bottle)
                if needsInit { self.setActivity(nil, for: bottle.id) }
                self.trackRunning(process, in: bottle.id)
            } catch {
                if needsInit { self.setActivity(nil, for: bottle.id) }
                self.show(error, title: "Could not open \(tool.displayName)")
            }
        }
    }

    // MARK: - Opening files from Finder

    func handleOpen(_ urls: [URL]) {
        let files = urls.filter { $0.isFileURL }
        guard !files.isEmpty else { return }
        var pending: [URL] = []
        if case .openFiles(let existing) = sheet { pending = existing }
        let known = Set(pending.map { $0.standardizedFileURL.path })
        for url in files where !known.contains(url.standardizedFileURL.path) {
            pending.append(url)
        }
        sheet = .openFiles(pending)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Runs files chosen in the bottle chooser (already confirmed there).
    func runOpenedFiles(_ urls: [URL], in bottle: Bottle) {
        sheet = nil
        selectedBottleID = bottle.id
        for url in urls {
            guard AppModel.isRunnable(url) else {
                show(title: "Can’t run “\(url.lastPathComponent)”",
                     message: "Decanter runs Windows programs: .exe, .msi, .bat, .cmd and .lnk files.")
                continue
            }
            launchExternal(url, in: bottle)
        }
    }

    /// Creates a new bottle named after the first file and runs the files in it.
    func runOpenedFilesInNewBottle(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let name = suggestedBottleName(base: first.deletingPathExtension().lastPathComponent)
        let created: Bottle
        do {
            created = try store.create(name: name)
        } catch {
            show(error, title: "Could not create the bottle")
            return
        }
        reloadBottles()
        runOpenedFiles(urls, in: created)
    }

    func handleDrop(_ providers: [NSItemProvider], in bottle: Bottle) -> Bool {
        var accepted = false
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            accepted = true
            let bottleID = bottle.id
            _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                guard let url = url else { return }
                Task { @MainActor in
                    guard let self = self, let target = self.bottle(id: bottleID) else { return }
                    self.requestLaunch(url, in: target)
                }
            }
        }
        return accepted
    }

    // MARK: - Pinned and discovered programs

    func rescanPrograms(for bottle: Bottle) {
        guard !scanningBottles.contains(bottle.id) else { return }
        scanningBottles.insert(bottle.id)
        let scanner = self.scanner
        Task {
            let found = await Task.detached(priority: .utility) {
                scanner.scan(bottle: bottle)
            }.value
            self.discoveredPrograms[bottle.id] = found
            self.scanningBottles.remove(bottle.id)
        }
    }

    func isPinned(_ program: DiscoveredProgram, in bottle: Bottle) -> Bool {
        bottle.programs.contains { $0.windowsPath.lowercased() == program.windowsPath.lowercased() }
    }

    func pin(_ program: DiscoveredProgram, in bottle: Bottle) {
        guard var current = self.bottle(id: bottle.id), !isPinned(program, in: current) else { return }
        current.programs.append(PinnedProgram(name: program.name, windowsPath: program.windowsPath))
        do {
            try store.save(current)
            replace(current)
        } catch {
            show(error, title: "Could not pin “\(program.name)”")
        }
    }

    func unpin(_ program: PinnedProgram, in bottle: Bottle) {
        guard var current = self.bottle(id: bottle.id) else { return }
        current.programs.removeAll { $0.id == program.id }
        do {
            try store.save(current)
            replace(current)
        } catch {
            show(error, title: "Could not unpin “\(program.name)”")
        }
    }

    func hostURL(for program: PinnedProgram, in bottle: Bottle) -> URL? {
        PathMapper(prefix: bottle.prefixURL).hostURL(forWindowsPath: program.windowsPath)
    }

    func showInFinder(_ program: PinnedProgram, in bottle: Bottle) {
        guard let url = hostURL(for: program, in: bottle),
              FileManager.default.fileExists(atPath: url.path) else {
            show(title: "File not found", message: program.windowsPath)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func createShortcut(for program: PinnedProgram, in bottle: Bottle) {
        let builder = ShortcutBuilder(launcher: launcher)
        do {
            let url = try builder.createShortcut(name: program.name, bottle: bottle, program: program)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } catch {
            show(error, title: "Could not create a shortcut for “\(program.name)”")
        }
    }

    /// Icon of the Windows program as Finder shows it (generic for .exe files).
    func icon(forHostURL url: URL?) -> NSImage {
        if let url = url, FileManager.default.fileExists(atPath: url.path) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: "exe") ?? .data)
    }

    // MARK: - Winetricks

    /// Plain verb words such as "vcrun2022" or "csmt=on"; nothing that looks like an option or
    /// contains shell or path characters.
    nonisolated static func isPlausibleVerb(_ verb: String) -> Bool {
        guard !verb.isEmpty, verb.count <= 64, !verb.hasPrefix("-") else { return false }
        return verb.unicodeScalars.allSatisfy { c in
            switch c {
            case "A"..."Z", "a"..."z", "0"..."9", "_", ".", "=", "-":
                return true
            default:
                return false
            }
        }
    }

    func runWinetricks(_ verbs: [String], in bottle: Bottle) {
        let valid = verbs.filter { AppModel.isPlausibleVerb($0) }
        guard !valid.isEmpty else { return }
        let winetricks = self.winetricks
        setActivity("Winetricks: \(valid.joined(separator: ", "))…", for: bottle.id)
        Task {
            do {
                let result = try await winetricks.run(verbs: valid, in: bottle)
                self.setActivity(nil, for: bottle.id)
                if result.status != 0 {
                    let tail = String(result.output.suffix(2000))
                    self.show(title: "Winetricks exited with status \(result.status)", message: tail)
                }
                self.rescanPrograms(for: bottle)
            } catch {
                self.setActivity(nil, for: bottle.id)
                self.show(error, title: "Winetricks failed")
            }
        }
    }

    // MARK: - Logs

    func logs(for bottle: Bottle) -> [LogEntry] {
        let fm = FileManager.default
        let prefix = bottle.url.lastPathComponent + "-"
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? fm.contentsOfDirectory(at: paths.logsRoot, includingPropertiesForKeys: keys,
                                                     options: [.skipsHiddenFiles]) else {
            return []
        }
        var entries: [LogEntry] = []
        for url in urls {
            let name = url.lastPathComponent
            guard name.hasPrefix(prefix), url.pathExtension == "log" else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            entries.append(LogEntry(url: url, name: name,
                                    modified: values?.contentModificationDate ?? Date.distantPast,
                                    size: Int64(values?.fileSize ?? 0)))
        }
        return entries.sorted { $0.modified > $1.modified }
    }

    /// The last ~256 KiB of a log file.
    func logContents(_ entry: LogEntry) -> String {
        guard let handle = try? FileHandle(forReadingFrom: entry.url) else { return "" }
        defer { try? handle.close() }
        let limit: UInt64 = 256 * 1024
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > limit ? size - limit : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if start > 0 { text = "…\n" + text }
        return text
    }

    func deleteLog(_ entry: LogEntry) {
        do {
            try FileManager.default.removeItem(at: entry.url)
            objectWillChange.send()
        } catch {
            show(error, title: "Could not delete the log")
        }
    }

    // MARK: - Runtimes

    func setDefaultRuntime(_ id: String?) {
        var prefs = DecanterPreferences.load(from: paths)
        prefs.defaultRuntimeID = id
        do {
            try prefs.save(to: paths)
        } catch {
            show(error, title: "Could not save preferences")
        }
        reloadRuntimes()
    }

    func canRemove(_ runtime: WineRuntime) -> Bool {
        runtime.kind == .managed || runtime.kind == .custom
    }

    func removeRuntime(_ runtime: WineRuntime) {
        var prefs = DecanterPreferences.load(from: paths)
        if runtime.kind == .managed {
            do {
                try installer.uninstall(runtime)
            } catch {
                show(error, title: "Could not remove \(runtime.name)")
                return
            }
        } else if runtime.kind == .custom {
            prefs.customRuntimes.removeAll { $0.id == runtime.id }
        } else {
            show(title: "Can’t remove \(runtime.name)",
                 message: "This runtime was installed outside Decanter. Remove it the way it was installed.")
            return
        }
        if prefs.defaultRuntimeID == runtime.id { prefs.defaultRuntimeID = nil }
        do {
            try prefs.save(to: paths)
        } catch {
            show(error, title: "Could not save preferences")
        }
        reloadRuntimes()
    }

    /// Lets the user pick a Wine folder (the folder holding bin/wine, or a Wine .app).
    func addWineFolder() {
        let panel = NSOpenPanel()
        panel.title = "Add Wine Folder"
        panel.message = "Choose a folder that contains bin/wine, or a Wine app."
        panel.prompt = "Add"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        addWineFolder(url)
    }

    func addWineFolder(_ url: URL) {
        let candidates: [URL] = [
            url,
            url.appendingPathComponent("Contents/Resources/wine", isDirectory: true),
        ]
        var found: WineRuntime?
        for candidate in candidates {
            if let runtime = RuntimeDiscovery.inspect(root: candidate, kind: .custom) {
                found = runtime
                break
            }
        }
        if found == nil, let root = RuntimeInstaller.findWineRoot(in: url) {
            found = RuntimeDiscovery.inspect(root: root, kind: .custom)
        }
        guard let runtime = found else {
            show(title: "No Wine found",
                 message: "“\(url.lastPathComponent)” does not contain bin/wine or bin/wine64.")
            return
        }
        var prefs = DecanterPreferences.load(from: paths)
        if !prefs.customRuntimes.contains(where: { $0.id == runtime.id }) {
            prefs.customRuntimes.append(runtime)
        }
        do {
            try prefs.save(to: paths)
        } catch {
            show(error, title: "Could not save preferences")
        }
        reloadRuntimes()
    }

    func loadReleases(force: Bool = false) {
        if isLoadingReleases { return }
        if !force && !releases.isEmpty { return }
        isLoadingReleases = true
        releasesError = nil
        let catalog = self.catalog
        Task {
            do {
                let list = try await catalog.fetchReleases()
                self.releases = list
                self.isLoadingReleases = false
            } catch {
                self.releasesError = error.localizedDescription
                self.isLoadingReleases = false
            }
        }
    }

    /// The newest verifiable stable build, else the newest verifiable build of any channel.
    /// Builds without a published SHA-256 are never recommended (the installer refuses them).
    var recommendedRelease: RuntimeRelease? {
        let verifiable = releases.filter { RuntimeInstaller.isVerifiable($0) }
        return verifiable.first(where: { $0.channel == "stable" }) ?? verifiable.first
    }

    func isInstalled(_ release: RuntimeRelease) -> Bool {
        runtimes.contains { $0.kind == .managed && $0.id.hasSuffix(release.id) }
    }

    func install(_ release: RuntimeRelease, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard installProgress[release.id] == nil else { return }
        installProgress[release.id] = 0
        let installer = self.installer
        let releaseID = release.id
        Task {
            do {
                let runtime = try await installer.install(release, progress: { [weak self] value in
                    Task { @MainActor in
                        guard let self = self, self.installProgress[releaseID] != nil else { return }
                        self.installProgress[releaseID] = value
                    }
                })
                self.installProgress.removeValue(forKey: releaseID)
                self.reloadRuntimes()
                if self.defaultRuntimeID == nil && self.runtimes.count == 1 {
                    self.setDefaultRuntime(runtime.id)
                }
                completion?(true)
            } catch {
                self.installProgress.removeValue(forKey: releaseID)
                self.show(error, title: "Could not install \(release.name)")
                completion?(false)
            }
        }
    }

    func revealDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([paths.root])
    }
}
