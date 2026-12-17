import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Cuts the links stock Wine makes from a prefix to the rest of the Mac:
///
/// * `drive_c`, `drive_c/users` and `dosdevices` must be real folders: a link there (to anywhere,
///   even inside the prefix, e.g. `drive_c` → `x.app`) is replaced by a real folder.
/// * `dosdevices/z:` → `/` (the whole disk as drive Z:), drives Wine adds for mounted volumes,
///   and device entries (`com1` → `/dev/…`): every entry in `dosdevices` whose target is outside
///   the prefix is removed; `c:` is kept as (or pointed back at) `../drive_c`.
/// * `drive_c/users/<user>/Desktop`, `Documents`, `Downloads`, … → the user's real folders: every
///   symbolic link under `drive_c/users` (up to `usersSearchDepth` levels) that points outside
///   the prefix is replaced by an empty real folder (only the link is removed; the Mac folder it
///   pointed to is never touched).
///
/// A link counts as pointing outside when its text does (absolute path outside the prefix, or a
/// relative path that climbs out of it) or when it resolves outside. All changes are made through
/// folder descriptors (`openat` / `unlinkat` / `mkdirat` / `symlinkat`, see `SafePath`), so a
/// program that swaps folders for links while sealing runs cannot redirect them.
///
/// Idempotent and cheap; Decanter runs it after `wineboot --init` and before every launch of a
/// sealed or sandboxed bottle. It changes files only, never the registry. Links elsewhere in the
/// prefix are not examined: Decanter's own host-side code never follows links in a prefix.
public enum PrefixSealer {
    /// How deep below `drive_c/users` links are looked for. Wine's deepest link is
    /// `users/<user>/AppData/Roaming/Microsoft/Windows/Templates` (6 levels).
    static let usersSearchDepth = 6

    /// Seals the prefix. Returns human-readable descriptions of the changes made ([] when the
    /// prefix was already sealed). Throws when the prefix itself is a symbolic link.
    @discardableResult
    public static func seal(prefix: URL) throws -> [String] {
        try process(prefix: prefix, fix: true)
    }

    /// Problems that `seal` would fix; [] means the prefix is sealed.
    public static func audit(prefix: URL) -> [String] {
        (try? process(prefix: prefix, fix: false)) ?? ["The bottle's Windows folder is a symbolic link."]
    }

    // MARK: - Implementation

    private final class Context {
        let fix: Bool
        let prefixPath: String
        let resolvedPrefix: URL
        var notes: [String] = []

        init(fix: Bool, prefixPath: String) {
            self.fix = fix
            self.prefixPath = prefixPath
            self.resolvedPrefix = SafePath.resolved(URL(fileURLWithPath: prefixPath, isDirectory: true))
        }

        /// True when the link `name` (text `target`) in the folder at lexical path `folderPath`
        /// (inside the prefix) points outside the prefix, judged by its text and by resolving it.
        func pointsOutside(target: String, folderPath: String) -> Bool {
            let lexical = PathMapper.normalize(target.hasPrefix("/") ? target : folderPath + "/" + target)
            let insideByText = SafePath.components(lexical).starts(with: SafePath.components(prefixPath))
                || SafePath.components(lexical).starts(with: SafePath.components(resolvedPrefix.path))
            guard insideByText else { return true }
            let resolved = SafePath.resolved(URL(fileURLWithPath: lexical))
            return !SafePath.isInside(resolved, root: resolvedPrefix)
        }
    }

    private static func process(prefix: URL, fix: Bool) throws -> [String] {
        if SafePath.isSymlink(prefix) {
            throw DecanterError.unsupported(
                "The bottle's Windows folder (\(prefix.path)) is a symbolic link; refusing to use it.")
        }
        guard SafePath.isRealDirectory(prefix) else { return [] }
        let prefixPath = PathMapper.normalize(prefix.standardizedFileURL.path)
        let prefixFD = open(prefixPath, SafePath.directoryFlags)
        guard prefixFD >= 0 else {
            throw DecanterError.unsupported("cannot open \(prefixPath) (error \(errno))")
        }
        defer { close(prefixFD) }
        let context = Context(fix: fix, prefixPath: prefixPath)

        // drive_c and drive_c/users must be real folders (a link is replaced, wherever it points).
        if let driveC = try realFolder("drive_c", in: prefixFD, label: "drive_c", context: context) {
            defer { close(driveC) }
            if let users = try realFolder("users", in: driveC, label: "drive_c/users", context: context) {
                defer { close(users) }
                try walk(users, path: prefixPath + "/drive_c/users", label: "drive_c/users", depth: 1,
                         context: context)
            }
        }

        // dosdevices: a real folder; every entry pointing outside goes; C: is pointed back at drive_c.
        let hasDriveC = SafePath.fileType("drive_c", in: prefixFD) == mode_t(S_IFDIR)
        if SafePath.fileType("dosdevices", in: prefixFD) == mode_t(S_IFLNK) {
            let destination = SafePath.linkTarget("dosdevices", in: prefixFD) ?? "?"
            if fix {
                _ = unlinkat(prefixFD, "dosdevices", 0)
                context.notes.append("Removed the dosdevices link (to \(sanitize(destination)))")
            } else {
                context.notes.append("dosdevices is a link to \(sanitize(destination))")
            }
        }
        let dosType = SafePath.fileType("dosdevices", in: prefixFD)
        if dosType == mode_t(S_IFDIR) {
            let dosFD = openat(prefixFD, "dosdevices", SafePath.directoryFlags)
            if dosFD >= 0 {
                defer { close(dosFD) }
                try sealDosdevices(dosFD, path: prefixPath + "/dosdevices", context: context)
            }
        } else if dosType == nil && fix && hasDriveC {
            // Wine recreates z: → / only when dosdevices is missing, so keep the folder around.
            guard mkdirat(prefixFD, "dosdevices", 0o755) == 0 else {
                throw DecanterError.unsupported("cannot create \(prefixPath)/dosdevices")
            }
            let dosFD = openat(prefixFD, "dosdevices", SafePath.directoryFlags)
            if dosFD >= 0 {
                _ = symlinkat("../drive_c", dosFD, "c:")
                close(dosFD)
            }
            context.notes.append("Recreated dosdevices with drive C: only")
        } else if let dosType = dosType, dosType != mode_t(S_IFDIR) {
            if fix {
                SafePath.removeTree("dosdevices", in: prefixFD)
                context.notes.append("Removed dosdevices, which was not a folder")
            } else {
                context.notes.append("dosdevices is not a folder")
            }
        }
        return context.notes
    }

    /// Opens `name` in `parent` when it is a real folder. A link (anywhere) or a file in its
    /// place is replaced by an empty folder when fixing, or reported. Returns nil when missing or
    /// when only reporting a problem.
    private static func realFolder(_ name: String, in parent: Int32, label: String,
                                   context: Context) throws -> Int32? {
        guard let type = SafePath.fileType(name, in: parent) else { return nil }
        if type != mode_t(S_IFDIR) {
            let what = type == mode_t(S_IFLNK)
                ? "a link to \(sanitize(SafePath.linkTarget(name, in: parent) ?? "?"))" : "not a folder"
            guard context.fix else {
                context.notes.append("\(label) is \(what)")
                return nil
            }
            guard unlinkat(parent, name, 0) == 0, mkdirat(parent, name, 0o755) == 0 else {
                throw DecanterError.unsupported("cannot replace \(label) with a folder")
            }
            context.notes.append("Replaced \(label) (\(what)) with an empty folder")
        }
        let fd = openat(parent, name, SafePath.directoryFlags)
        return fd >= 0 ? fd : nil
    }

    private static func sealDosdevices(_ fd: Int32, path: String, context: Context) throws {
        for name in SafePath.entries(of: fd) {
            guard SafePath.fileType(name, in: fd) == mode_t(S_IFLNK),
                  let destination = SafePath.linkTarget(name, in: fd) else { continue }
            let isDriveC = name.lowercased() == "c:"
            let outside = context.pointsOutside(target: destination, folderPath: path)
            // C: must lead to drive_c itself, nowhere else in the prefix.
            let wrongC = isDriveC && PathMapper.normalize(path + "/" + destination)
                != context.prefixPath + "/drive_c"
            guard outside || wrongC else { continue }
            let shown = sanitize(destination)
            if context.fix {
                guard unlinkat(fd, name, 0) == 0 else {
                    throw DecanterError.unsupported("cannot remove \(path)/\(name)")
                }
                if isDriveC {
                    guard symlinkat("../drive_c", fd, name) == 0 else {
                        throw DecanterError.unsupported("cannot recreate drive C: in \(path)")
                    }
                    context.notes.append("Pointed drive C: back at the bottle (it pointed to \(shown))")
                } else {
                    context.notes.append("Removed \(describe(dosdevice: name)) (it pointed to \(shown))")
                }
            } else if isDriveC {
                context.notes.append("drive C: points to \(shown), not the bottle's drive_c")
            } else {
                context.notes.append("\(describe(dosdevice: name)) points to \(shown), outside the bottle")
            }
        }
    }

    private static func walk(_ fd: Int32, path: String, label: String, depth: Int, context: Context) throws {
        guard depth <= usersSearchDepth else { return }
        for name in SafePath.entries(of: fd) {
            let entryLabel = label + "/" + sanitize(name)
            guard let type = SafePath.fileType(name, in: fd) else { continue }
            if type == mode_t(S_IFLNK) {
                let destination = SafePath.linkTarget(name, in: fd) ?? "?"
                guard context.pointsOutside(target: destination, folderPath: path) else { continue }
                if context.fix {
                    guard unlinkat(fd, name, 0) == 0, mkdirat(fd, name, 0o755) == 0 else {
                        throw DecanterError.unsupported("cannot replace the link \(path)/\(name)")
                    }
                    context.notes.append("Replaced the link \(entryLabel) (to \(sanitize(destination))) with an empty folder")
                } else {
                    context.notes.append("\(entryLabel) is a link to \(sanitize(destination)), outside the bottle")
                }
            } else if type == mode_t(S_IFDIR) {
                let child = openat(fd, name, SafePath.directoryFlags)
                guard child >= 0 else { continue }
                defer { close(child) }
                try walk(child, path: path + "/" + name, label: entryLabel, depth: depth + 1, context: context)
            }
        }
    }

    /// Link targets and names come from the prefix, i.e. from the programs in it: control
    /// characters are made visible before they end up in a terminal or the app.
    static func sanitize(_ text: String) -> String {
        TextSanitizer.visible(text)
    }

    /// "drive Z:" for "z:", "device com1" for anything else.
    static func describe(dosdevice name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        if scalars.count == 2, scalars[1] == ":" {
            return "drive \(name.uppercased())"
        }
        return "device \(sanitize(name))"
    }
}
