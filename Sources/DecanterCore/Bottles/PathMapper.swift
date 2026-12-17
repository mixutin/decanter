import Foundation

/// Converts between Windows paths inside a bottle and host paths. Pure (no Wine needed).
public struct PathMapper: Sendable {
    public let prefix: URL

    public init(prefix: URL) {
        self.prefix = prefix
    }

    /// "C:\\Program Files\\x.exe" → <prefix>/drive_c/Program Files/x.exe. Drive letters map via
    /// <prefix>/dosdevices/<letter>: (Wine names them "c:", "z:"; a bare "c" is accepted too).
    /// "C:" falls back to <prefix>/drive_c when no symlink exists, and "Z:" to "/" while the
    /// prefix has no dosdevices folder at all.
    /// Returns nil for non-absolute input or an unmapped drive.
    public func hostURL(forWindowsPath path: String) -> URL? {
        let scalars = Array(path.unicodeScalars)
        guard scalars.count >= 2, scalars[1] == ":" else { return nil }
        let first = scalars[0]
        guard (first >= "A" && first <= "Z") || (first >= "a" && first <= "z") else { return nil }
        let letter = String(Character(first)).lowercased()

        var rest = ""
        rest.unicodeScalars.append(contentsOf: scalars[2...])
        if let firstRest = rest.first, firstRest != "\\" && firstRest != "/" {
            // "C:foo" is drive-relative, not absolute.
            return nil
        }
        guard let root = driveRoot(letter: letter) else { return nil }

        let components = rest.split(whereSeparator: { $0 == "\\" || $0 == "/" })
        var full = root
        for component in components {
            full += "/" + String(component)
        }
        return URL(fileURLWithPath: PathMapper.normalize(full))
    }

    /// True when `url` is drive_c itself or inside it (lexically or after resolving symlinks).
    public func isInsideDriveC(_ url: URL) -> Bool {
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        let pairs: [(String, String)] = [
            (PathMapper.normalize(url.path), PathMapper.normalize(driveC.path)),
            (PathMapper.normalize(url.resolvingSymlinksInPath().path),
             PathMapper.normalize(prefix.resolvingSymlinksInPath()
                .appendingPathComponent("drive_c", isDirectory: true).path)),
        ]
        return pairs.contains { pair in
            pair.0 == pair.1 || pair.0.hasPrefix(pair.1 + "/")
        }
    }

    /// Host path inside drive_c → "C:\\...". Anything else → "Z:" + path with "\\" separators.
    /// The Z: form only works while the bottle still has drive Z: (see `driveRoot(letter:)`).
    public func windowsPath(forHostURL url: URL) -> String {
        let driveC = prefix.appendingPathComponent("drive_c", isDirectory: true)
        let pairs: [(String, String)] = [
            (PathMapper.normalize(url.path), PathMapper.normalize(driveC.path)),
            (PathMapper.normalize(url.resolvingSymlinksInPath().path),
             PathMapper.normalize(prefix.resolvingSymlinksInPath()
                .appendingPathComponent("drive_c", isDirectory: true).path)),
        ]
        for (hostPath, drivePath) in pairs {
            if hostPath == drivePath { return "C:\\" }
            if hostPath.hasPrefix(drivePath + "/") {
                let relative = String(hostPath.dropFirst(drivePath.count + 1))
                return "C:\\" + relative.replacingOccurrences(of: "/", with: "\\")
            }
        }
        let hostPath = PathMapper.normalize(url.path)
        return "Z:" + hostPath.replacingOccurrences(of: "/", with: "\\")
    }

    /// Absolute host path the given drive letter (lowercase) points at, or nil.
    /// "c" falls back to <prefix>/drive_c. "z" falls back to "/" only while the prefix has no
    /// dosdevices folder yet (Wine creates z: → / when it sets the prefix up); once dosdevices
    /// exists, a missing z: link means the drive was removed (bottle isolated from Mac files).
    func driveRoot(letter: String) -> String? {
        let fm = FileManager.default
        let dosdevices = prefix.appendingPathComponent("dosdevices", isDirectory: true)
        for name in [letter + ":", letter] {
            let link = dosdevices.appendingPathComponent(name).path
            if let destination = try? fm.destinationOfSymbolicLink(atPath: link) {
                if destination.hasPrefix("/") {
                    return PathMapper.normalize(destination)
                }
                return PathMapper.normalize(dosdevices.path + "/" + destination)
            }
        }
        if letter == "c" {
            return PathMapper.normalize(prefix.appendingPathComponent("drive_c", isDirectory: true).path)
        }
        if letter == "z" {
            var isDirectory: ObjCBool = false
            let hasDosdevices = fm.fileExists(atPath: dosdevices.path, isDirectory: &isDirectory)
                && isDirectory.boolValue
            return hasDosdevices ? nil : "/"
        }
        return nil
    }

    /// Lexically normalises an absolute POSIX path: collapses "//", removes "." and resolves "..".
    /// Does not touch the file system.
    static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for component in path.split(separator: "/", omittingEmptySubsequences: true) {
            if component == "." { continue }
            if component == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(component)
        }
        return "/" + parts.joined(separator: "/")
    }
}
