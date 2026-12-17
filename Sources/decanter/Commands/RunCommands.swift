import Foundation
import DecanterCore

/// `decanter run <bottle> <program> [--wait] [-- args…]` and
/// `decanter install <bottle> <installer> [-- args…]` (= run --wait).
enum RunCommand {
    static func run(_ argv: [String], context: CLIContext, forceWait: Bool) async throws {
        let args = try Arguments(argv)
        try args.validate(flags: ["wait"])
        let bottleName = try args.require(0, "bottle name")
        let program = try args.require(1, forceWait ? "installer path" : "program path")
        // Extra positionals after the program are passed on too, followed by everything after "--".
        let programArguments = args.rest(from: 2) + args.passthrough
        let wait = forceWait || args.flag("wait")

        let bottle = try context.store.bottle(named: bottleName)
        let target = CLIHelpers.normalizeProgram(program)
        if bottle.settings.isolation == .open {
            IsolationCLI.printWarning("warning: “\(bottle.name)” is an open bottle: this program can read and change your Mac's files.",
                                      strong: true)
        }

        if !bottle.isInitialized {
            print("Setting up the Wine prefix for “\(bottle.name)” first (this can take a minute)…")
        }

        if wait {
            print("Running \(target) in “\(bottle.name)”…")
            let result = try await context.launcher.runAndWait(bottle: bottle, program: target,
                                                               arguments: programArguments)
            if !result.output.isEmpty {
                printUntrusted(result.output)
            }
            if result.status != 0 {
                printErr("\(target) exited with status \(result.status)")
                throw ExitCode(CLIHelpers.exitCode(forStatus: result.status))
            }
            print("Finished.")
        } else {
            let process = try await context.launcher.launch(bottle: bottle, program: target,
                                                            arguments: programArguments)
            print("Started \(target) in “\(bottle.name)” (pid \(process.processIdentifier)).")
            print("Logs: \(context.paths.logsRoot.path)")
        }
    }
}

/// `decanter tool <bottle> <tool>`
enum ToolCommand {
    static func run(_ argv: [String], context: CLIContext) async throws {
        let args = try Arguments(argv)
        try args.validate(maxPositionals: 2)
        let bottleName = try args.require(0, "bottle name")
        let toolNames = WineTool.allCases.map { $0.rawValue }.joined(separator: "|")
        let toolName = try args.require(1, "tool (\(toolNames))")
        guard let tool = WineTool(rawValue: toolName.lowercased()) else {
            throw UsageError("unknown tool '\(toolName)' (one of: \(toolNames))")
        }
        let bottle = try context.store.bottle(named: bottleName)
        let process = try await context.launcher.openTool(tool, in: bottle)
        print("Opened \(tool.displayName) in “\(bottle.name)” (pid \(process.processIdentifier)).")
    }
}

/// `decanter winetricks <bottle> <verb>…`
enum WinetricksCommand {
    static func run(_ argv: [String], context: CLIContext) async throws {
        let args = try Arguments(argv)
        try args.validate()
        let bottleName = try args.require(0, "bottle name")
        let verbs = args.rest(from: 1) + args.passthrough
        if verbs.isEmpty {
            throw UsageError("missing winetricks verb(s), e.g. `decanter winetricks <bottle> corefonts`")
        }
        let bottle = try context.store.bottle(named: bottleName)
        let winetricks = Winetricks(paths: context.paths, launcher: context.launcher)
        print("Running winetricks \(verbs.joined(separator: " ")) in “\(bottle.name)”…")
        let result = try await winetricks.run(verbs: verbs, in: bottle)
        if !result.output.isEmpty {
            printUntrusted(result.output)
        }
        if result.status != 0 {
            printErr("winetricks exited with status \(result.status)")
            throw ExitCode(CLIHelpers.exitCode(forStatus: result.status))
        }
        print("Done.")
    }
}

/// `decanter kill <bottle>`
enum KillCommand {
    static func run(_ argv: [String], context: CLIContext) async throws {
        let args = try Arguments(argv)
        try args.validate(maxPositionals: 1)
        let bottleName = try args.require(0, "bottle name")
        let bottle = try context.store.bottle(named: bottleName)
        try await context.launcher.killAll(in: bottle)
        print("Stopped all Wine processes in “\(bottle.name)”.")
    }
}
