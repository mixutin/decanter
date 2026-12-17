import Foundation
import DecanterCore

/// CLI helpers for bottle isolation (sandboxed / sealed / open), shared by the bottles and run commands.
enum IsolationCLI {
    /// Strong warning shown when a bottle is (or is about to be) open.
    static let openWarning = """
    WARNING: an "open" bottle is NOT isolated from your Mac. Windows programs in it can read and
    change every file your user account can (drive Z: is your whole disk, and the Windows Desktop,
    Documents and Downloads folders are your Mac's), and nothing stops them from installing
    themselves to start with your Mac. Use "open" only for software you fully trust.
    """

    /// Warning shown when a bottle is sealed (no OS sandbox).
    static let sealedWarning = """
    warning: "sealed" removes drive Z: and the links to your Mac folders, but Windows programs are
    not run inside the macOS sandbox, so a program that deliberately bypasses Wine can still reach
    your files. Prefer "sandboxed" unless a program does not work with it.
    """

    /// Prints `text` to stderr, in bold red when stderr is a terminal.
    static func printWarning(_ text: String, strong: Bool = false) {
        if Terminal.stderrIsTTY {
            let style = strong ? "\u{1B}[1;31m" : "\u{1B}[33m"
            printErr(style + text + "\u{1B}[0m")
        } else {
            printErr(text)
        }
    }

    static func parseIsolation(_ value: String) throws -> IsolationLevel {
        guard let level = IsolationLevel(rawValue: value.lowercased()) else {
            let all = IsolationLevel.allCases.map { $0.rawValue }.joined(separator: ", ")
            throw UsageError("unknown isolation level '\(value)' (one of: \(all))")
        }
        return level
    }

    /// Asks before making a bottle open. On a terminal it asks y/N unless `yes`; elsewhere `--yes`
    /// is required. Returns false when the user declined.
    static func confirmOpen(bottleName: String, yes: Bool) throws -> Bool {
        printWarning(openWarning, strong: true)
        if yes { return true }
        guard Terminal.stdinIsTTY else {
            throw CLIError("refusing to make “\(bottleName)” open without confirmation; pass --yes to confirm")
        }
        return confirm("Make “\(bottleName)” open and give its programs access to your Mac?")
    }

    /// Validates a folder to share read-only with a bottle: must be absolute and exist, and pass
    /// `SharedFolderPolicy` (never /, the home folder or a folder containing it, or Decanter's
    /// data; folders holding credentials need confirmation). Returns the standardized path.
    static func validatedSharePath(_ raw: String, yes: Bool, dataRoot: URL) throws -> String {
        var path = raw
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == "~" {
            path = home
        } else if path.hasPrefix("~/") {
            path = home + "/" + String(path.dropFirst(2))
        }
        guard path.hasPrefix("/") else {
            throw UsageError("shared folder must be an absolute path, got '\(raw)'")
        }
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        guard FileManager.default.fileExists(atPath: standardized) else {
            throw CLIError("shared folder does not exist: \(standardized)")
        }
        switch SharedFolderPolicy.verdict(for: standardized, home: URL(fileURLWithPath: home, isDirectory: true),
                                          dataRoot: dataRoot) {
        case .refused(let reason):
            throw CLIError("refusing to share \(standardized): \(reason)")
        case .needsConfirmation(let reason):
            printWarning("warning: \(reason) Programs in the bottle could read and upload everything in \(standardized).")
            if !yes {
                guard Terminal.stdinIsTTY else {
                    throw CLIError("refusing to share \(standardized) without confirmation; pass --yes to confirm")
                }
                guard confirm("Share \(standardized) with this bottle?") else {
                    throw CLIError("not shared")
                }
            }
        case .allowed:
            break
        }
        return standardized
    }

    /// True when two paths name the same location (as written, standardized or resolved).
    static func samePath(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let ua = URL(fileURLWithPath: a), ub = URL(fileURLWithPath: b)
        if ua.standardizedFileURL.path == ub.standardizedFileURL.path { return true }
        return SafePath.resolved(ua).path == SafePath.resolved(ub).path
    }

    static func describe(_ level: IsolationLevel) -> String {
        "\(level.rawValue) - \(level.displayName)"
    }

    /// One-line explanation of what protects this bottle on this host.
    static func protectionNote(for level: IsolationLevel) -> String? {
        switch level {
        case .sandboxed:
            return SandboxProfile.isSupported
                ? nil
                : "the macOS sandbox (/usr/bin/sandbox-exec) is not available on this system, so programs run sealed but not sandboxed"
        case .sealed:
            return "not sandboxed: programs that bypass Wine can still reach your files"
        case .open:
            return "NOT isolated: programs can read and change your Mac's files"
        }
    }

    /// Problems found in the bottle's prefix, or nil when the prefix has not been set up yet.
    static func audit(_ bottle: Bottle) -> [String]? {
        guard FileManager.default.fileExists(atPath: bottle.prefixURL.path) else { return nil }
        return PrefixSealer.audit(prefix: bottle.prefixURL)
    }

    /// Re-creates drive Z: (→ "/") for a bottle that was switched to open, as stock Wine has it.
    /// Returns a description of what changed, if anything.
    static func restoreOpenAccess(_ bottle: Bottle) throws -> [String] {
        let fm = FileManager.default
        let dosdevices = bottle.prefixURL.appendingPathComponent("dosdevices", isDirectory: true)
        guard fm.fileExists(atPath: dosdevices.path) else { return [] }
        var changes: [String] = []
        let zLink = dosdevices.appendingPathComponent("z:")
        if (try? fm.attributesOfItem(atPath: zLink.path)) == nil {
            try fm.createSymbolicLink(atPath: zLink.path, withDestinationPath: "/")
            changes.append("restored drive Z: (your whole disk)")
        }
        // Let Wine's next prefix update re-create the links to your Mac folders.
        let flag = bottle.prefixURL.appendingPathComponent(".update-timestamp")
        if let data = try? Data(contentsOf: flag),
           String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "disable" {
            try? fm.removeItem(at: flag)
        }
        return changes
    }
}
