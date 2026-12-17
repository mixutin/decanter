import Foundation
import DecanterCore

enum BottlesCommand {
    static func run(_ argv: [String], context: CLIContext) async throws {
        let args = try Arguments(argv)
        let sub = args.positional(0) ?? "list"
        switch sub {
        case "list", "ls":
            try args.validate(maxPositionals: 1)
            try list(context: context)
        case "create", "new":
            try args.validate(flags: ["no-init", "no-network", "yes"],
                              options: ["runtime", "windows", "arch", "graphics", "isolation"],
                              maxPositionals: 2)
            try await create(args, context: context)
        case "delete", "rm", "remove":
            try args.validate(flags: ["yes"], maxPositionals: 2)
            let name = try args.require(1, "bottle name")
            try await delete(name: name, yes: args.flag("yes"), context: context)
        case "info", "show":
            try args.validate(maxPositionals: 2)
            let name = try args.require(1, "bottle name")
            try info(name: name, context: context)
        case "verify", "check":
            try args.validate(maxPositionals: 2)
            let name = try args.require(1, "bottle name")
            try verify(name: name, context: context)
        case "set":
            try args.validate(flags: ["yes"])
            let name = try args.require(1, "bottle name")
            let assignments = args.rest(from: 2)
            if assignments.isEmpty {
                throw UsageError("missing key=value settings")
            }
            try await applyAssignments(name: name, assignments: assignments, yes: args.flag("yes"),
                                       context: context)
        case "rename", "mv":
            try args.validate(maxPositionals: 3)
            let name = try args.require(1, "bottle name")
            let newName = try args.require(2, "new name")
            let bottle = try context.store.bottle(named: name)
            let renamed = try context.store.rename(bottle, to: newName)
            print("Renamed “\(bottle.name)” to “\(renamed.name)”")
        case "duplicate", "copy", "cp":
            try args.validate(maxPositionals: 3)
            let name = try args.require(1, "bottle name")
            let newName = try args.require(2, "new name")
            let bottle = try context.store.bottle(named: name)
            // Stop the bottle first: running programs could change the prefix while it is copied.
            try? await context.launcher.killAll(in: bottle)
            let copy = try context.store.duplicate(bottle, as: newName)
            try context.launcher.sealIfNeeded(copy)
            print("Duplicated “\(bottle.name)” as “\(copy.name)” at \(copy.url.path)")
        default:
            throw UsageError("unknown bottles subcommand '\(sub)'")
        }
    }

    // MARK: - list

    static func list(context: CLIContext) throws {
        let bottles = try context.store.list()
        if bottles.isEmpty {
            print("No bottles yet. Create one with `decanter bottles create <name>`.")
            return
        }
        let rows = bottles.map { b -> [String] in
            [
                b.name,
                b.runtimeID ?? "(default)",
                b.settings.windowsVersion.rawValue,
                b.settings.arch.rawValue,
                b.settings.graphics.rawValue,
                String(b.programs.count),
                b.settings.isolation.rawValue,
                b.isInitialized ? "ready" : "not initialized",
            ]
        }
        printTable(headers: ["name", "runtime", "windows", "arch", "graphics", "pinned", "isolation", "state"],
                   rows: rows)
    }

    // MARK: - create

    static func create(_ args: Arguments, context: CLIContext) async throws {
        let name = try args.require(1, "bottle name")
        var settings = BottleSettings()
        if let value = args.option("windows") {
            settings.windowsVersion = try parseWindows(value)
        }
        if let value = args.option("arch") {
            settings.arch = try parseArch(value)
        }
        if let value = args.option("graphics") {
            settings.graphics = try parseGraphics(value)
        }
        if let value = args.option("isolation") {
            settings.isolation = try IsolationCLI.parseIsolation(value)
        }
        if args.flag("no-network") {
            settings.networkAccess = false
        }
        switch settings.isolation {
        case .open:
            guard try IsolationCLI.confirmOpen(bottleName: name, yes: args.flag("yes")) else {
                print("Cancelled.")
                return
            }
        case .sealed:
            IsolationCLI.printWarning(IsolationCLI.sealedWarning)
        case .sandboxed:
            if let note = IsolationCLI.protectionNote(for: .sandboxed) {
                IsolationCLI.printWarning("warning: \(note).")
            }
        }
        var runtimeID: String?
        if let value = args.option("runtime"), !value.isEmpty, value != "default" {
            guard let runtime = context.discovery.runtime(id: value) else {
                throw DecanterError.runtimeNotFound(value)
            }
            runtimeID = runtime.id
        }
        if settings.graphics == .d3dmetal {
            let runtime = runtimeID.flatMap { context.discovery.runtime(id: $0) } ?? context.discovery.defaultRuntime()
            if let runtime = runtime, !runtime.supportsD3DMetal {
                printErr("warning: \(runtime.name) does not include D3DMetal; the d3dmetal backend needs a Game Porting Toolkit runtime.")
            }
        }

        let bottle = try context.store.create(name: name, runtimeID: runtimeID, settings: settings)
        print("Created bottle “\(bottle.name)” at \(bottle.url.path)")

        if args.flag("no-init") {
            print("The Wine prefix will be set up the first time a program runs in it.")
            return
        }
        print("Setting up the Wine prefix (this can take a minute)…")
        do {
            try await context.launcher.initializePrefix(bottle)
        } catch {
            printErr("The bottle was created, but setting up its Wine prefix failed.")
            printErr("It will be retried the first time a program runs in it.")
            throw error
        }
        print("Bottle “\(bottle.name)” is ready.")
        if let problems = IsolationCLI.audit(bottle), !problems.isEmpty, bottle.settings.isolation != .open {
            IsolationCLI.printWarning("warning: the new prefix is not fully sealed:")
            for problem in problems { printErr("  - \(problem)") }
        }
    }

    // MARK: - delete

    static func delete(name: String, yes: Bool, context: CLIContext) async throws {
        let bottle = try context.store.bottle(named: name)
        if !yes && Terminal.stdinIsTTY {
            guard confirm("Delete bottle “\(bottle.name)” and everything installed in it?") else {
                print("Cancelled.")
                return
            }
        }
        if bottle.isInitialized {
            // Stop any Wine processes still using the prefix; ignore failures (e.g. no runtime).
            try? await context.launcher.killAll(in: bottle)
        }
        try context.store.delete(bottle)
        print("Deleted bottle “\(bottle.name)”")
    }

    // MARK: - info

    static func info(name: String, context: CLIContext) throws {
        let bottle = try context.store.bottle(named: name)
        let s = bottle.settings
        let runtimeText: String
        if let id = bottle.runtimeID {
            if let runtime = context.discovery.runtime(id: id) {
                runtimeText = "\(runtime.name) (\(runtime.id))"
            } else {
                runtimeText = "\(id) (not installed)"
            }
        } else if let runtime = context.discovery.defaultRuntime() {
            runtimeText = "default: \(runtime.name) (\(runtime.id))"
        } else {
            runtimeText = "default (no runtime installed)"
        }

        print("Name:          \(bottle.name)")
        print("ID:            \(bottle.id.uuidString)")
        print("Runtime:       \(runtimeText)")
        print("Created:       \(CLIHelpers.formatDate(bottle.created))")
        print("State:         \(bottle.isInitialized ? "ready" : "not initialized")")
        print("Directory:     \(bottle.url.path)")
        print("Prefix:        \(bottle.prefixURL.path)")
        print("C: drive:      \(bottle.driveC.path)")
        print("")
        printSecurity(bottle)
        print("")
        print("Settings:")
        print("  windows      \(s.windowsVersion.rawValue) (\(s.windowsVersion.displayName))")
        print("  arch         \(s.arch.rawValue)")
        print("  graphics     \(s.graphics.rawValue) (\(s.graphics.displayName))")
        print("  esync        \(yesNo(s.esync))")
        print("  msync        \(yesNo(s.msync))")
        print("  retina       \(yesNo(s.retinaMode))")
        print("  hud          \(yesNo(s.metalHUD))")
        print("  dxvk-async   \(yesNo(s.dxvkAsync))")
        print("  debug        \(s.wineDebug)")
        if !s.environment.isEmpty {
            print("  environment:")
            for key in s.environment.keys.sorted() {
                print("    \(key)=\(s.environment[key] ?? "")")
            }
        }
        if !s.dllOverrides.isEmpty {
            print("  dll overrides:")
            for key in s.dllOverrides.keys.sorted() {
                print("    \(key)=\(s.dllOverrides[key] ?? "")")
            }
        }
        print("")
        if bottle.programs.isEmpty {
            print("Pinned programs: none")
        } else {
            print("Pinned programs:")
            let rows = bottle.programs.map { p -> [String] in
                [p.name, p.windowsPath, p.arguments.joined(separator: " ")]
            }
            printTable(headers: ["name", "path", "arguments"], rows: rows)
        }
    }

    /// The "Security" block of `bottles info`.
    static func printSecurity(_ bottle: Bottle) {
        let s = bottle.settings
        print("Security:")
        print("  Isolation:      \(IsolationCLI.describe(s.isolation))")
        if let note = IsolationCLI.protectionNote(for: s.isolation) {
            print("                  \(note)")
        }
        print("  Network:        \(networkText(s))")
        print("  Clipboard:      \(clipboardText(s))")
        if s.sharedFolders.isEmpty {
            print("  Shared folders: none")
        } else {
            print("  Shared folders: (read-only)")
            for folder in s.sharedFolders {
                let missing = FileManager.default.fileExists(atPath: folder) ? "" : " (missing)"
                print("    \(folder)\(missing)")
            }
        }
        if s.isolation == .open {
            print("  Prefix seal:    not applied (open bottles keep drive Z: and links to your Mac folders)")
        } else if let problems = IsolationCLI.audit(bottle) {
            if problems.isEmpty {
                print("  Prefix seal:    OK (no drives or folder links lead outside the bottle)")
            } else {
                print("  Prefix seal:    \(problems.count) problem(s); they are fixed before the next launch:")
                for problem in problems { print("    - \(problem)") }
            }
        } else {
            print("  Prefix seal:    prefix not set up yet")
        }
    }

    static func clipboardText(_ s: BottleSettings) -> String {
        if s.clipboardAccess { return "on" }
        return s.isolation == .sandboxed ? "off" : "off (not enforced: only sandboxed bottles can block the clipboard)"
    }

    static func networkText(_ s: BottleSettings) -> String {
        if s.networkAccess { return "on" }
        return s.isolation == .sandboxed ? "off" : "off (not enforced: only sandboxed bottles can block the network)"
    }

    // MARK: - verify

    /// `bottles verify <name>`: prints the isolation audit; exit status 1 when anything is wrong.
    static func verify(name: String, context: CLIContext) throws {
        let bottle = try context.store.bottle(named: name)
        let s = bottle.settings
        var problems: [String] = []
        var prefixNeedsSealing = false

        print("Bottle:          \(bottle.name)")
        print("Isolation:       \(IsolationCLI.describe(s.isolation))")
        print("Network:         \(networkText(s))")
        print("Clipboard:       \(clipboardText(s))")
        print("sandbox-exec:    \(SandboxProfile.isSupported ? "available (/usr/bin/sandbox-exec)" : "not available")")

        switch s.isolation {
        case .open:
            problems.append("isolation is open: programs in this bottle can read and change your Mac's files")
        case .sealed:
            problems.append("isolation is sealed: programs are not run inside the macOS sandbox")
        case .sandboxed:
            if !SandboxProfile.isSupported {
                problems.append("the macOS sandbox (/usr/bin/sandbox-exec) is not available on this system")
            }
        }

        if let audit = IsolationCLI.audit(bottle) {
            if s.isolation == .open {
                print("Prefix seal:     not applied (open bottle)")
            } else if audit.isEmpty {
                print("Prefix seal:     OK")
            } else {
                print("Prefix seal:     \(audit.count) problem(s)")
                problems.append(contentsOf: audit)
                prefixNeedsSealing = true
            }
        } else {
            print("Prefix seal:     prefix not set up yet (it is sealed when it is created)")
        }
        if s.isolation == .sandboxed && SandboxProfile.isSupported,
           let runtime = try? context.launcher.runtime(for: bottle) {
            let profileURL = context.launcher.sandboxProfileURL(for: bottle)
            let current = SandboxProfile.make(bottle: bottle, runtime: runtime,
                                              home: context.launcher.homeDirectory)
            if let saved = try? String(contentsOf: profileURL, encoding: .utf8) {
                print("Sandbox profile: \(saved == current ? "up to date" : "differs from the current one (it is rewritten before every launch)") (\(profileURL.path))")
            } else {
                print("Sandbox profile: not written yet (it is written before every launch)")
            }
        }
        if bottle.settings.isolation != .open {
            let shortcuts = ShortcutBuilder.shortcuts(forBottleID: bottle.id)
            if !shortcuts.isEmpty {
                print("Mac shortcuts:   \(shortcuts.count) in ~/Applications/Decanter (they start Wine the same way as Decanter at the time they were made)")
            }
        }

        print("")
        if problems.isEmpty {
            print("No problems found.")
            return
        }
        print("Problems:")
        for problem in problems { print("  - \(problem)") }
        if prefixNeedsSealing {
            print("")
            print("Prefix problems are fixed automatically before the next program starts in this bottle.")
        }
        throw ExitCode(1)
    }

    // MARK: - set

    static func applyAssignments(name: String, assignments: [String], yes: Bool,
                                 context: CLIContext) async throws {
        var bottle = try context.store.bottle(named: name)
        let originalSettings = bottle.settings
        for assignment in assignments {
            guard let eq = assignment.firstIndex(of: "=") else {
                throw UsageError("expected key=value, got '\(assignment)'")
            }
            let rawKey = String(assignment[..<eq])
            let key = rawKey.lowercased()
            let value = String(assignment[assignment.index(after: eq)...])

            if key.hasPrefix("env.") {
                let varName = String(rawKey.dropFirst(4))
                guard !varName.isEmpty, !varName.contains("=") else {
                    throw UsageError("invalid environment variable name in '\(assignment)'")
                }
                if value.isEmpty {
                    bottle.settings.environment.removeValue(forKey: varName)
                } else {
                    bottle.settings.environment[varName] = value
                }
                continue
            }
            if key.hasPrefix("dll.") {
                let dll = String(rawKey.dropFirst(4))
                guard !dll.isEmpty else {
                    throw UsageError("missing DLL name in '\(assignment)'")
                }
                if value.isEmpty {
                    bottle.settings.dllOverrides.removeValue(forKey: dll)
                } else {
                    bottle.settings.dllOverrides[dll] = value
                }
                continue
            }

            switch key {
            case "windows":
                bottle.settings.windowsVersion = try parseWindows(value)
            case "arch":
                bottle.settings.arch = try parseArch(value)
            case "graphics":
                bottle.settings.graphics = try parseGraphics(value)
            case "esync":
                bottle.settings.esync = try parseBool(value, key: rawKey)
            case "msync":
                bottle.settings.msync = try parseBool(value, key: rawKey)
            case "retina":
                bottle.settings.retinaMode = try parseBool(value, key: rawKey)
            case "hud":
                bottle.settings.metalHUD = try parseBool(value, key: rawKey)
            case "dxvk-async":
                bottle.settings.dxvkAsync = try parseBool(value, key: rawKey)
            case "debug":
                bottle.settings.wineDebug = value
            case "isolation":
                bottle.settings.isolation = try IsolationCLI.parseIsolation(value)
            case "clipboard":
                bottle.settings.clipboardAccess = try parseBool(value, key: rawKey)
            case "network":
                bottle.settings.networkAccess = try parseBool(value, key: rawKey)
            case "share+":
                let path = try IsolationCLI.validatedSharePath(value, yes: yes, dataRoot: context.paths.root)
                if !bottle.settings.sharedFolders.contains(where: { IsolationCLI.samePath($0, path) }) {
                    bottle.settings.sharedFolders.append(path)
                }
            case "share-":
                guard !value.isEmpty else {
                    throw UsageError("share- expects a path")
                }
                let before = bottle.settings.sharedFolders.count
                let target = value.hasPrefix("/") ? value : CLIHelpers.absoluteHostPath(value)
                bottle.settings.sharedFolders.removeAll { IsolationCLI.samePath($0, target) || $0 == value }
                if bottle.settings.sharedFolders.count == before {
                    throw CLIError("“\(value)” is not shared with “\(bottle.name)”")
                }
            case "runtime":
                if value.isEmpty || value == "default" {
                    bottle.runtimeID = nil
                } else {
                    guard let runtime = context.discovery.runtime(id: value) else {
                        throw DecanterError.runtimeNotFound(value)
                    }
                    bottle.runtimeID = runtime.id
                }
            default:
                throw UsageError("unknown setting '\(rawKey)'")
            }
        }

        let newIsolation = bottle.settings.isolation
        if newIsolation != originalSettings.isolation {
            switch newIsolation {
            case .open:
                guard try IsolationCLI.confirmOpen(bottleName: bottle.name, yes: yes) else {
                    print("Cancelled; nothing was changed.")
                    return
                }
            case .sealed:
                IsolationCLI.printWarning(IsolationCLI.sealedWarning)
            case .sandboxed:
                if let note = IsolationCLI.protectionNote(for: .sandboxed) {
                    IsolationCLI.printWarning("warning: \(note).")
                }
            }
        }

        try context.store.save(bottle)
        print("Updated bottle “\(bottle.name)”")
        if bottle.settings.isolation != originalSettings.isolation {
            // A Mac shortcut keeps the isolation it was made with: remove the bottle's shortcuts.
            for app in ShortcutBuilder.removeShortcuts(forBottleID: bottle.id) {
                print("Removed the Mac shortcut \(app.path) (it was made for the old isolation level; create it again with `decanter shortcut`).")
            }
        }

        let newSettings = bottle.settings
        if newSettings.isolation != originalSettings.isolation
            || newSettings.networkAccess != originalSettings.networkAccess
            || newSettings.clipboardAccess != originalSettings.clipboardAccess
            || newSettings.sharedFolders != originalSettings.sharedFolders {
            print("Security settings apply to programs started from now on; restart running ones (`decanter kill \(bottle.name)`).")
        }
        if newSettings.isolation != originalSettings.isolation && bottle.isInitialized {
            if newSettings.isolation == .open {
                for change in try IsolationCLI.restoreOpenAccess(bottle) { print("  \(change)") }
            } else {
                let changes = try context.launcher.sealIfNeeded(bottle)
                if changes.isEmpty {
                    print("The prefix is sealed.")
                } else {
                    print("Sealed the prefix:")
                    for change in changes { print("  \(change)") }
                }
            }
        }
        if bottle.isInitialized && newSettings.arch != originalSettings.arch {
            printErr("warning: the architecture of an existing Wine prefix cannot change; the new arch applies only to a fresh bottle.")
        }
        let registryChanged = newSettings.windowsVersion != originalSettings.windowsVersion
            || newSettings.retinaMode != originalSettings.retinaMode
        if bottle.isInitialized && registryChanged {
            print("Applying settings to the Wine prefix…")
            try await context.launcher.applySettings(bottle)
        }
    }

    // MARK: - parsing helpers

    static func parseWindows(_ value: String) throws -> WindowsVersion {
        guard let v = WindowsVersion(rawValue: value.lowercased()) else {
            let all = WindowsVersion.allCases.map { $0.rawValue }.joined(separator: ", ")
            throw UsageError("unknown Windows version '\(value)' (one of: \(all))")
        }
        return v
    }

    static func parseArch(_ value: String) throws -> PrefixArch {
        guard let v = PrefixArch(rawValue: value.lowercased()) else {
            throw UsageError("unknown arch '\(value)' (win64 or win32)")
        }
        guard v.isSupportedOnThisHost else {
            throw CLIError(PrefixArch.win32UnsupportedMessage)
        }
        return v
    }

    static func parseGraphics(_ value: String) throws -> GraphicsBackend {
        guard let v = GraphicsBackend(rawValue: value.lowercased()) else {
            let all = GraphicsBackend.allCases.map { $0.rawValue }.joined(separator: ", ")
            throw UsageError("unknown graphics backend '\(value)' (one of: \(all))")
        }
        return v
    }

    static func parseBool(_ value: String, key: String) throws -> Bool {
        switch value.lowercased() {
        case "1", "true", "yes", "y", "on": return true
        case "0", "false", "no", "n", "off": return false
        default: throw UsageError("\(key) expects yes or no, got '\(value)'")
        }
    }

    static func yesNo(_ value: Bool) -> String {
        value ? "yes" : "no"
    }
}
