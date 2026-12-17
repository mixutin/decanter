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
            try args.validate(flags: ["no-init"], options: ["runtime", "windows", "arch", "graphics"],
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
        case "set":
            try args.validate()
            let name = try args.require(1, "bottle name")
            let assignments = args.rest(from: 2)
            if assignments.isEmpty {
                throw UsageError("missing key=value settings")
            }
            try await applyAssignments(name: name, assignments: assignments, context: context)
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
            let copy = try context.store.duplicate(bottle, as: newName)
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
                b.isInitialized ? "ready" : "not initialized",
            ]
        }
        printTable(headers: ["name", "runtime", "windows", "arch", "graphics", "pinned", "state"], rows: rows)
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

    // MARK: - set

    static func applyAssignments(name: String, assignments: [String], context: CLIContext) async throws {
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

        try context.store.save(bottle)
        print("Updated bottle “\(bottle.name)”")

        let newSettings = bottle.settings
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
