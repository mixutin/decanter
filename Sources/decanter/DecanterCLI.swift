import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import DecanterCore

/// Shared objects for one CLI invocation.
struct CLIContext {
    let paths: DecanterPaths
    let store: BottleStore
    let discovery: RuntimeDiscovery
    let launcher: WineLauncher

    init() {
        let paths = DecanterPaths.default
        let store = BottleStore(paths: paths)
        let discovery = RuntimeDiscovery(paths: paths)
        self.paths = paths
        self.store = store
        self.discovery = discovery
        self.launcher = WineLauncher(store: store, discovery: discovery,
                                     runner: ProcessRunner(inheritsLogDescriptor: true))
    }
}

@main
struct DecanterCLI {
    static let version = "0.1.0"

    static let usage = """
    decanter \(version) - run Windows programs on macOS with Wine, organised in bottles.

    Usage: decanter <command> [arguments]

    Runtimes:
      runtimes [list]                         List installed Wine runtimes (* = default)
      runtimes available                      List Wine builds that can be downloaded
      runtimes install <release-id> [--allow-unverified]
                                              Download and install a Wine build (refuses
                                              builds without a published SHA-256 unless allowed)
      runtimes add <path> [--name N]          Add a Wine folder (containing bin/wine)
      runtimes default <runtime-id>           Set the default runtime
      runtimes remove <runtime-id>            Uninstall a managed runtime or forget a custom one

    Bottles:
      bottles [list]                          List bottles
      bottles create <name> [--runtime ID] [--windows win10] [--arch win64|win32]
                     [--graphics wined3d|dxvk|d3dmetal] [--isolation sandboxed|sealed|open]
                     [--no-network] [--no-init] [--yes]
      bottles delete <name> [--yes]           Delete a bottle and everything in it
      bottles info <name>                     Show settings, security, paths and pinned programs
      bottles verify <name>                   Check the bottle's isolation (exit 1 on problems)
      bottles set <name> key=value... [--yes] Keys: windows, arch, graphics, esync, msync, retina,
                                              hud, dxvk-async, debug, env.NAME, dll.NAME, runtime,
                                              isolation=sandboxed|sealed|open, network=on|off, clipboard=on|off,
                                              share+=PATH, share-=PATH (read-only shared folder)
      bottles rename <name> <new-name>
      bottles duplicate <name> <new-name>

    Isolation (default: sandboxed):
      sandboxed   No drive Z: or links to your Mac folders, and every Wine process runs in the
                  macOS sandbox: it can write only inside its bottle and cannot read your home
                  folder (except shared folders, read-only).
      sealed      No drive Z: or Mac folder links, but no macOS sandbox (compatibility fallback).
      open        Stock Wine: programs can read and change your files. Needs --yes or confirmation.

    Programs:
      run <bottle> <program> [--wait] [-- args...]
      install <bottle> <installer> [-- args...]   Same as run --wait
      programs <bottle> [--pin <windows-path> [--name N]]
      tool <bottle> <winecfg|regedit|taskmgr|control|cmd|explorer|uninstaller|notepad>
      winetricks <bottle> <verb>...
      kill <bottle>                           Stop every Wine process in the bottle
      shortcut <bottle> <pinned-name-or-windows-path> [--name N] [--dir DIR]

    Recipes:
      recipes [list]
      recipes run <recipe-id> [--bottle NAME]

    Other:
      paths                                   Show where Decanter keeps its data
      version                                 Show the version
      help                                    Show this help
    """

    static func main() async {
        let argv = Array(CommandLine.arguments.dropFirst())
        let code = await run(argv)
        exit(code)
    }

    static func run(_ argv: [String]) async -> Int32 {
        guard let command = argv.first else {
            print(usage)
            return 0
        }
        let rest = Array(argv.dropFirst())

        // `decanter <command> --help` prints usage (only before a `--` separator).
        let beforeSeparator = rest.prefix { $0 != "--" }
        if beforeSeparator.contains("--help") || beforeSeparator.contains("-h") {
            print(usage)
            return 0
        }

        do {
            switch command {
            case "help", "--help", "-h":
                print(usage)
            case "version", "--version":
                print("decanter \(version)")
            case "paths":
                try PathsCommand.run(rest)
            case "runtimes", "runtime":
                try await RuntimesCommand.run(rest, context: CLIContext())
            case "bottles", "bottle":
                try await BottlesCommand.run(rest, context: CLIContext())
            case "run":
                try await RunCommand.run(rest, context: CLIContext(), forceWait: false)
            case "install":
                try await RunCommand.run(rest, context: CLIContext(), forceWait: true)
            case "programs":
                try ProgramsCommand.run(rest, context: CLIContext())
            case "shortcut":
                try ShortcutCommand.run(rest, context: CLIContext())
            case "tool":
                try await ToolCommand.run(rest, context: CLIContext())
            case "winetricks":
                try await WinetricksCommand.run(rest, context: CLIContext())
            case "kill":
                try await KillCommand.run(rest, context: CLIContext())
            case "recipes", "recipe":
                try await RecipesCommand.run(rest, context: CLIContext())
            default:
                printErr("error: unknown command '\(command)'")
                printErr(usage)
                return 64
            }
            return 0
        } catch let error as UsageError {
            printErr("error: \(error.message)")
            printErr(usage)
            return 64
        } catch let exitCode as ExitCode {
            return exitCode.code
        } catch {
            printErr("error: " + TextSanitizer.visible(error.localizedDescription, keepNewlines: true))
            return 1
        }
    }
}

// MARK: - Shared helpers

enum CLIHelpers {
    /// "C:\..." style path (drive letter followed by a colon).
    static func looksLikeWindowsPath(_ path: String) -> Bool {
        let chars = Array(path)
        guard chars.count >= 2 else { return false }
        return chars[0].isASCII && chars[0].isLetter && chars[1] == ":"
    }

    /// Expands a leading "~" and makes a relative host path absolute (relative to the cwd).
    static func absoluteHostPath(_ path: String) -> String {
        var p = path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if p == "~" {
            p = home
        } else if p.hasPrefix("~/") {
            p = home + "/" + String(p.dropFirst(2))
        }
        return URL(fileURLWithPath: p).standardizedFileURL.path
    }

    /// Windows paths are passed through; host paths are made absolute.
    static func normalizeProgram(_ program: String) -> String {
        looksLikeWindowsPath(program) ? program : absoluteHostPath(program)
    }

    /// Last component of a Windows or host path, without its extension.
    static func baseName(ofPath path: String) -> String {
        let last = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? path
        if let dot = last.lastIndex(of: "."), dot != last.startIndex {
            return String(last[..<dot])
        }
        return last
    }

    /// Maps a process status to a shell exit code (never 0 for a failure).
    static func exitCode(forStatus status: Int32) -> Int32 {
        if status == 0 { return 0 }
        let low = status & 0xFF
        return low == 0 ? 1 : low
    }

    static func formatDate(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: date)
    }
}
