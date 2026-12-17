import Foundation
import DecanterCore

enum RuntimesCommand {
    static func run(_ argv: [String], context: CLIContext) async throws {
        let args = try Arguments(argv)
        let sub = args.positional(0) ?? "list"
        switch sub {
        case "list", "ls":
            try args.validate(maxPositionals: 1)
            list(context: context)
        case "available":
            try args.validate(maxPositionals: 1)
            try await available(context: context)
        case "install":
            try args.validate(flags: ["allow-unverified"], maxPositionals: 2)
            let releaseID = try args.require(1, "release id (see `decanter runtimes available`)")
            try await install(releaseID: releaseID, allowUnverified: args.flag("allow-unverified"),
                              context: context)
        case "add":
            try args.validate(options: ["name"], maxPositionals: 2)
            let path = try args.require(1, "path to a Wine folder")
            try add(path: path, name: args.option("name"), context: context)
        case "default":
            try args.validate(maxPositionals: 2)
            let id = try args.require(1, "runtime id")
            try setDefault(id: id, context: context)
        case "remove", "rm", "uninstall":
            try args.validate(maxPositionals: 2)
            let id = try args.require(1, "runtime id")
            try remove(id: id, context: context)
        default:
            throw UsageError("unknown runtimes subcommand '\(sub)'")
        }
    }

    static func list(context: CLIContext) {
        let runtimes = context.discovery.discover()
        if runtimes.isEmpty {
            print("No Wine runtimes found. Install one with `decanter runtimes install <release-id>`")
            print("(see `decanter runtimes available`) or add one with `decanter runtimes add <path>`.")
            return
        }
        let defaultID = context.discovery.defaultRuntime()?.id
        let rows = runtimes.map { r -> [String] in
            [
                r.id,
                r.name,
                r.version ?? "-",
                r.kind.rawValue,
                r.supportsD3DMetal ? "yes" : "no",
                r.id == defaultID ? "*" : "",
            ]
        }
        printTable(headers: ["id", "name", "version", "kind", "d3dmetal", "default"], rows: rows)
    }

    static func available(context: CLIContext) async throws {
        let releases = try await RuntimeCatalog().fetchReleases()
        if releases.isEmpty {
            print("No downloadable Wine builds were found.")
            return
        }
        let installed = context.discovery.discover().filter { $0.kind == .managed }
        let rows = releases.map { r -> [String] in
            let isInstalled = installed.contains { $0.id == r.id || $0.id.hasSuffix(":" + r.id) }
            return [
                r.id,
                r.name,
                r.version,
                r.channel,
                r.sizeBytes.map { formatBytes($0) } ?? "-",
                RuntimeInstaller.isVerifiable(r) ? "yes" : "no",
                isInstalled ? "yes" : "",
            ]
        }
        printTable(headers: ["id", "name", "version", "channel", "size", "verified", "installed"], rows: rows)
    }

    static func install(releaseID: String, allowUnverified: Bool, context: CLIContext) async throws {
        let releases = try await RuntimeCatalog().fetchReleases()
        guard let release = releases.first(where: { $0.id == releaseID })
            ?? releases.first(where: { $0.id.lowercased() == releaseID.lowercased() }) else {
            throw CLIError("no downloadable Wine build with id '\(releaseID)' (see `decanter runtimes available`)")
        }
        if !RuntimeInstaller.isVerifiable(release) {
            guard allowUnverified else {
                throw CLIError("\(release.name) has no published SHA-256 checksum, so its download cannot be verified."
                               + " Pick another build, or rerun with --allow-unverified if you trust the source.")
            }
            printErr("warning: \(release.name) has no published SHA-256 checksum; installing it unverified.")
        }
        print("Installing \(release.name) from \(release.downloadURL.absoluteString)")
        let bar = ProgressBar(label: "Downloading")
        let installer = RuntimeInstaller(paths: context.paths)
        let runtime: WineRuntime
        do {
            runtime = try await installer.install(release, allowUnverified: allowUnverified,
                                                  progress: { fraction in
                bar.update(fraction)
            })
        } catch {
            bar.finish()
            throw error
        }
        bar.finish()
        print("Installed \(runtime.name) as \(runtime.id)")
        let prefs = DecanterPreferences.load(from: context.paths)
        if prefs.defaultRuntimeID == nil {
            print("It will be used by bottles that do not name a runtime"
                  + " (change with `decanter runtimes default <runtime-id>`).")
        }
    }

    static func add(path: String, name: String?, context: CLIContext) throws {
        let absolute = CLIHelpers.absoluteHostPath(path)
        let given = URL(fileURLWithPath: absolute, isDirectory: true)
        // Accept the Wine root itself, its bin/ directory, or the wine binary.
        var candidates: [URL] = [given]
        if given.lastPathComponent == "bin" {
            candidates.append(given.deletingLastPathComponent())
        }
        let parent = given.deletingLastPathComponent()
        if parent.lastPathComponent == "bin" {
            candidates.append(parent.deletingLastPathComponent())
        }
        var found: WineRuntime?
        for candidate in candidates {
            if let runtime = RuntimeDiscovery.inspect(root: candidate, kind: .custom, name: name) {
                found = runtime
                break
            }
        }
        guard let runtime = found else {
            throw DecanterError.invalidFile("\(absolute) does not contain an executable bin/wine or bin/wine64")
        }
        var prefs = DecanterPreferences.load(from: context.paths)
        if let index = prefs.customRuntimes.firstIndex(where: { $0.id == runtime.id }) {
            prefs.customRuntimes[index] = runtime
        } else {
            prefs.customRuntimes.append(runtime)
        }
        try prefs.save(to: context.paths)
        print("Added \(runtime.name) as \(runtime.id)")
    }

    static func setDefault(id: String, context: CLIContext) throws {
        guard let runtime = context.discovery.runtime(id: id) else {
            throw DecanterError.runtimeNotFound(id)
        }
        var prefs = DecanterPreferences.load(from: context.paths)
        prefs.defaultRuntimeID = runtime.id
        try prefs.save(to: context.paths)
        print("Default runtime is now \(runtime.name) (\(runtime.id))")
    }

    static func remove(id: String, context: CLIContext) throws {
        var prefs = DecanterPreferences.load(from: context.paths)
        let isCustom = prefs.customRuntimes.contains { $0.id == id }
        if isCustom {
            prefs.customRuntimes.removeAll { $0.id == id }
            if prefs.defaultRuntimeID == id { prefs.defaultRuntimeID = nil }
            try prefs.save(to: context.paths)
            print("Removed custom runtime \(id)")
            return
        }
        guard let runtime = context.discovery.runtime(id: id) else {
            throw DecanterError.runtimeNotFound(id)
        }
        guard runtime.kind == .managed else {
            throw DecanterError.unsupported(
                "\(id) was not installed by Decanter (\(runtime.kind.rawValue)); remove it with the tool that installed it")
        }
        try RuntimeInstaller(paths: context.paths).uninstall(runtime)
        if prefs.defaultRuntimeID == id {
            prefs.defaultRuntimeID = nil
            try prefs.save(to: context.paths)
        }
        print("Uninstalled \(runtime.name)")
    }
}
