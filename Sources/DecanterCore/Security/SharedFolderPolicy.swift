import Foundation

/// Decides which Mac folders may be shared (read-only) with a sandboxed bottle. Used by the app,
/// the CLI and `SandboxProfile` (which drops refused folders even if bottle.json was edited by hand).
///
/// Sharing a folder adds an allow rule after the home-folder deny, and later SBPL rules win, so
/// sharing `/Users` or `~` would undo the whole read protection.
public enum SharedFolderPolicy {
    public enum Verdict: Equatable, Sendable {
        /// Fine to share.
        case allowed
        /// Allowed only after the user confirms (the reason says why it is risky).
        case needsConfirmation(String)
        /// Never shared.
        case refused(String)
    }

    /// Folders in the home folder that hold credentials or private app data.
    static let sensitiveHomeFolders = [
        "Library", ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker", ".config", ".netrc",
        ".password-store", ".local/share/keyrings", ".npmrc", ".pypirc", ".git-credentials",
    ]

    /// Verdict for sharing `path`. `home` is the user's home folder and `dataRoot` Decanter's data
    /// folder (bottles, runtimes, sandbox profiles); both are compared after resolving links.
    public static func verdict(for path: String, home: URL, dataRoot: URL?) -> Verdict {
        guard path.hasPrefix("/") else {
            return .refused("A shared folder must be an absolute path.")
        }
        let target = SafePath.components(SafePath.resolved(URL(fileURLWithPath: path, isDirectory: true)).path)
        let homeParts = SafePath.components(SafePath.resolved(home).path)
        if target.isEmpty {
            return .refused("Sharing the whole disk (/) would let the bottle read all of your files.")
        }
        if homeParts.starts(with: target) {
            return .refused("Sharing your home folder, or a folder that contains it, would let the bottle read all of your files.")
        }
        if let dataRoot = dataRoot {
            let data = SafePath.components(SafePath.resolved(dataRoot).path)
            if data.starts(with: target) || target.starts(with: data) {
                return .refused("Decanter's own data (other bottles, Wine runtimes, sandbox profiles) cannot be shared.")
            }
        }
        if target.starts(with: homeParts) {
            let relative = target.dropFirst(homeParts.count).joined(separator: "/")
            for sensitive in sensitiveHomeFolders
            where relative == sensitive || relative.hasPrefix(sensitive + "/") {
                return .needsConfirmation("~/\(sensitive) holds passwords, keys or private app data (mail, browser profiles, keychains).")
            }
        }
        return .allowed
    }

    /// True when `path` may appear in a generated sandbox profile (not refused).
    static func isUsable(_ path: String, home: URL) -> Bool {
        if case .refused = verdict(for: path, home: home, dataRoot: nil) { return false }
        return true
    }
}
