import Foundation
import DecanterCore

/// `decanter programs <bottle> [--pin <windows-path> [--name N]]`
enum ProgramsCommand {
    static func run(_ argv: [String], context: CLIContext) throws {
        let args = try Arguments(argv)
        try args.validate(options: ["pin", "name"], maxPositionals: 1)
        let bottleName = try args.require(0, "bottle name")
        var bottle = try context.store.bottle(named: bottleName)

        if args.option("name") != nil && args.option("pin") == nil {
            throw UsageError("--name is only used together with --pin")
        }

        if let pinPath = args.option("pin") {
            guard CLIHelpers.looksLikeWindowsPath(pinPath) else {
                throw UsageError("--pin expects a Windows path such as 'C:\\Program Files\\App\\app.exe'")
            }
            let mapper = PathMapper(prefix: bottle.prefixURL)
            guard let host = mapper.hostURL(forWindowsPath: pinPath),
                  FileManager.default.fileExists(atPath: host.path) else {
                throw DecanterError.programNotFound(pinPath)
            }
            let name = args.option("name") ?? CLIHelpers.baseName(ofPath: pinPath)
            if let index = bottle.programs.firstIndex(where: { $0.windowsPath.lowercased() == pinPath.lowercased() }) {
                bottle.programs[index].name = name
                print("Updated pinned program “\(name)”")
            } else {
                bottle.programs.append(PinnedProgram(name: name, windowsPath: pinPath))
                print("Pinned “\(name)” (\(pinPath))")
            }
            try context.store.save(bottle)
            print("")
        }

        if bottle.programs.isEmpty {
            print("Pinned programs: none")
        } else {
            print("Pinned programs:")
            let rows = bottle.programs.map { p -> [String] in [p.name, p.windowsPath] }
            printTable(headers: ["name", "path"], rows: rows)
        }
        print("")

        let discovered = ProgramScanner().scan(bottle: bottle)
        if discovered.isEmpty {
            print("Installed programs: none found")
        } else {
            print("Installed programs:")
            let rows = discovered.map { p -> [String] in
                [p.name, sourceName(p.source), p.windowsPath]
            }
            printTable(headers: ["name", "source", "path"], rows: rows)
        }
    }

    static func sourceName(_ source: DiscoveredProgram.Source) -> String {
        switch source {
        case .startMenu: return "Start Menu"
        case .programFiles: return "Program Files"
        }
    }
}

/// `decanter shortcut <bottle> <pinned-name-or-windows-path> [--name N] [--dir DIR]`
enum ShortcutCommand {
    static func run(_ argv: [String], context: CLIContext) throws {
        let args = try Arguments(argv)
        try args.validate(options: ["name", "dir"], maxPositionals: 2)
        let bottleName = try args.require(0, "bottle name")
        let target = try args.require(1, "pinned program name or Windows path")
        let bottle = try context.store.bottle(named: bottleName)

        let program: PinnedProgram
        if let pinned = bottle.programs.first(where: { $0.name.lowercased() == target.lowercased() })
            ?? bottle.programs.first(where: { $0.windowsPath.lowercased() == target.lowercased() }) {
            program = pinned
        } else if CLIHelpers.looksLikeWindowsPath(target) {
            let mapper = PathMapper(prefix: bottle.prefixURL)
            guard let host = mapper.hostURL(forWindowsPath: target),
                  FileManager.default.fileExists(atPath: host.path) else {
                throw DecanterError.programNotFound(target)
            }
            program = PinnedProgram(name: args.option("name") ?? CLIHelpers.baseName(ofPath: target),
                                    windowsPath: target)
        } else {
            throw CLIError("“\(target)” is neither a pinned program in “\(bottle.name)” nor a Windows path")
        }

        let name = args.option("name") ?? program.name
        var directory: URL?
        if let dir = args.option("dir") {
            directory = URL(fileURLWithPath: CLIHelpers.absoluteHostPath(dir), isDirectory: true)
        }
        let builder = ShortcutBuilder(launcher: context.launcher)
        let appURL = try builder.createShortcut(name: name, bottle: bottle, program: program, in: directory)
        print("Created \(appURL.path)")
    }
}
