import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Path helpers for code that runs OUTSIDE the sandbox (Decanter itself) and reads from or writes
/// into a bottle's prefix. Everything inside a prefix is writable by the Windows programs in it, so
/// a program can plant a symbolic link (say `drive_c/users/Public/Downloads/Decanter` → `~/Library`)
/// or swap a folder for a link while Decanter works, and wait for Decanter to write through it.
///
/// Every host-side change below a trusted root is therefore made through file descriptors: the root
/// is opened with `O_NOFOLLOW`, each folder below it with `openat(…, O_DIRECTORY | O_NOFOLLOW)`,
/// and files are created, renamed and removed relative to the folder descriptor (`openat` with
/// `O_CREAT | O_EXCL | O_NOFOLLOW`, `renameat`, `unlinkat`, `mkdirat`). Once Decanter holds a
/// folder's descriptor, swapping a path component for a link no longer changes where it writes.
/// Path-based checks (`resolved`, `isInside`) are only used to decide, never to act.
public enum SafePath {
    // MARK: - Resolving

    /// `url` made absolute, lexically normalised, with every symbolic link resolved (the macOS
    /// `/tmp` → `/private/tmp` and `/var` → `/private/var` links included, unlike
    /// `URL.resolvingSymlinksInPath()`, which strips `/private`). Components that do not exist
    /// yet are appended unchanged after the deepest existing ancestor. A dangling link is
    /// followed to where it points.
    public static func resolved(_ url: URL) -> URL {
        URL(fileURLWithPath: resolvedPath(url.standardizedFileURL.path, depth: 0))
    }

    static func resolvedPath(_ path: String, depth: Int) -> String {
        let absolute = PathMapper.normalize(path.hasPrefix("/") ? path
            : FileManager.default.currentDirectoryPath + "/" + path)
        guard depth < 32 else { return absolute } // link loop: give up resolving
        var head = absolute
        var tail: [String] = []
        while true {
            if let real = realPath(head) {
                return join(real, tail.reversed())
            }
            if let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: head) {
                // A link realpath(3) cannot resolve (dangling, or a loop): follow it by hand.
                let parent = (head as NSString).deletingLastPathComponent
                let target = destination.hasPrefix("/") ? destination : parent + "/" + destination
                return resolvedPath(join(target, tail.reversed()), depth: depth + 1)
            }
            if head == "/" || head.isEmpty { return absolute }
            tail.append((head as NSString).lastPathComponent)
            head = (head as NSString).deletingLastPathComponent
            if head.isEmpty { head = "/" }
        }
    }

    private static func join(_ base: String, _ components: [String]) -> String {
        var result = base
        for component in components {
            result = result.hasSuffix("/") ? result + component : result + "/" + component
        }
        return PathMapper.normalize(result)
    }

    private static func realPath(_ path: String) -> String? {
        guard let pointer = realpath(path, nil) else { return nil }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    // MARK: - Containment

    /// True when `url` is `root` itself or inside it, comparing whole path components of the
    /// resolved paths (so `/a/bc` is not inside `/a/b`, and links pointing out are caught).
    public static func isInside(_ url: URL, root: URL) -> Bool {
        let path = components(resolved(url).path)
        let rootPath = components(resolved(root).path)
        guard path.count >= rootPath.count else { return false }
        return Array(path.prefix(rootPath.count)) == rootPath
    }

    static func components(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    /// True when the item at `url` itself is a symbolic link (the link is not followed).
    public static func isSymlink(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK)
    }

    /// True when something (a file, folder or link, even a dangling one) exists at `url`.
    static func itemExists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// True for a real directory (not a link to one).
    public static func isRealDirectory(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFDIR)
    }

    /// Removes `url` when it is a symbolic link. Only the link goes; its target is never touched.
    public static func removeIfSymlink(_ url: URL) {
        if isSymlink(url) {
            _ = unlink(url.path)
        }
    }


    // MARK: - Descriptor-based folders

    /// Flags for opening a folder without following a link at the last component.
    static let directoryFlags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC

    /// Lexical components of `url` below `root`, or nil when `url` is not lexically inside it.
    static func relativeComponents(of url: URL, below root: URL) -> [String]? {
        let rootComponents = components(PathMapper.normalize(root.standardizedFileURL.path))
        let targetComponents = components(PathMapper.normalize(url.standardizedFileURL.path))
        guard targetComponents.count >= rootComponents.count,
              Array(targetComponents.prefix(rootComponents.count)) == rootComponents else { return nil }
        return Array(targetComponents.dropFirst(rootComponents.count))
    }

    /// Opens the trusted `root` folder (created when missing). Refuses a root that is a link.
    static func openRoot(_ root: URL, create: Bool) throws -> Int32 {
        let rootPath = PathMapper.normalize(root.standardizedFileURL.path)
        let rootURL = URL(fileURLWithPath: rootPath, isDirectory: true)
        if isSymlink(rootURL) {
            throw DecanterError.unsupported("\(rootPath) is a symbolic link; refusing to write through it")
        }
        if create && !itemExists(rootURL) {
            try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        }
        let fd = open(rootPath, directoryFlags)
        guard fd >= 0 else {
            throw DecanterError.unsupported("\(rootPath) is not a folder (error \(errno))")
        }
        return fd
    }

    /// Opens the folder `url` (inside `root`) and returns its descriptor (caller closes it).
    ///
    /// Walks down from `root` one component at a time with `openat(O_DIRECTORY | O_NOFOLLOW)`.
    /// With `repair`, a missing folder is created and a link in the way is removed (the link
    /// only, never its target) and replaced by a real folder; without it, a link or missing
    /// folder makes the call throw. Throws `.unsupported` when `url` is not lexically inside
    /// `root`, `root` is a link, or a component is a file.
    public static func openDirectory(_ url: URL, inside root: URL, repair: Bool) throws -> Int32 {
        guard let relative = relativeComponents(of: url, below: root) else {
            throw DecanterError.unsupported("\(url.path) is not inside \(root.path)")
        }
        var current = try openRoot(root, create: repair)
        var walked = PathMapper.normalize(root.standardizedFileURL.path)
        for component in relative {
            walked += "/" + component
            var attempts = 0
            while true {
                attempts += 1
                let next = openat(current, component, directoryFlags)
                if next >= 0 {
                    close(current)
                    current = next
                    break
                }
                let openError = errno
                guard repair, attempts <= 3 else {
                    close(current)
                    throw DecanterError.unsupported("cannot open the folder \(walked) (error \(openError))")
                }
                var info = stat()
                if fstatat(current, component, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                    // Missing: create it (EEXIST means someone raced us; try again).
                    if mkdirat(current, component, 0o755) != 0 && errno != EEXIST {
                        let error = errno
                        close(current)
                        throw DecanterError.unsupported("cannot create \(walked) (error \(error))")
                    }
                } else if (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFLNK) {
                    guard unlinkat(current, component, 0) == 0 else {
                        close(current)
                        throw DecanterError.unsupported("cannot remove the symbolic link at \(walked)")
                    }
                } else if (info.st_mode & mode_t(S_IFMT)) != mode_t(S_IFDIR) {
                    close(current)
                    throw DecanterError.unsupported("\(walked) is a file, not a folder")
                }
            }
        }
        return current
    }

    /// Makes sure `url` is a real directory inside `root`, creating whatever is missing. Every
    /// existing component between `root` and `url` that is a symbolic link is removed (the link
    /// only, never its target) and replaced by a real directory. `root` itself must be a real
    /// directory (it is created when missing). Throws `.unsupported` when containment cannot be
    /// guaranteed: `url` is not lexically inside `root`, `root` is a link, or a component is a file.
    public static func ensureRealDirectory(_ url: URL, inside root: URL) throws {
        let fd = try openDirectory(url, inside: root, repair: true)
        close(fd)
    }

    /// Entry names in the open folder `fd` (without "." and "..").
    static func entries(of fd: Int32) -> [String] {
        let copy = dup(fd)
        guard copy >= 0 else { return [] }
        guard let dir = fdopendir(copy) else {
            close(copy)
            return []
        }
        defer { closedir(dir) }
        var names: [String] = []
        while let entry = readdir(dir) {
            var value = entry.pointee
            let name = withUnsafePointer(to: &value.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            if name != "." && name != ".." { names.append(name) }
        }
        return names.sorted()
    }

    /// File type bits (`S_IFMT`) of `name` in folder `fd`, without following a link; nil if missing.
    static func fileType(_ name: String, in fd: Int32) -> mode_t? {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return info.st_mode & mode_t(S_IFMT)
    }

    /// Target text of the link `name` in folder `fd`, or nil when it is not a link.
    static func linkTarget(_ name: String, in fd: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4097)
        let count = readlinkat(fd, name, &buffer, 4096)
        guard count >= 0 else { return nil }
        let bytes = buffer[0..<Int(count)].map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Removes `name` from folder `fd`: a link or file is unlinked, a folder is emptied (never
    /// following a link inside it) and removed. Returns false when something could not be removed.
    @discardableResult
    static func removeTree(_ name: String, in fd: Int32, depth: Int = 0) -> Bool {
        guard let type = fileType(name, in: fd) else { return true }
        if type != mode_t(S_IFDIR) {
            return unlinkat(fd, name, 0) == 0
        }
        guard depth < 128 else { return false }
        let child = openat(fd, name, directoryFlags)
        guard child >= 0 else { return false }
        var ok = true
        for entry in entries(of: child) where !removeTree(entry, in: child, depth: depth + 1) {
            ok = false
        }
        close(child)
        return unlinkat(fd, name, AT_REMOVEDIR) == 0 && ok
    }

    // MARK: - Reading files

    /// Reads at most `maxBytes` from the regular file at `url`. Refuses a link at the last
    /// component, and anything that is not a regular file (a FIFO, a device, a folder), without
    /// blocking: the file is opened with `O_NONBLOCK | O_NOFOLLOW` and checked with `fstat`.
    /// With `followLinks`, a link at the last component is followed (still only to a regular file).
    public static func readRegularFile(_ url: URL, maxBytes: Int, followLinks: Bool = false) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | (followLinks ? 0 : O_NOFOLLOW))
        guard fd >= 0 else {
            throw DecanterError.invalidFile("cannot open \(url.lastPathComponent) (error \(errno))")
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw DecanterError.invalidFile("\(url.lastPathComponent) is not a regular file")
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while data.count < maxBytes {
            let wanted = min(buffer.count, maxBytes - data.count)
            let count = read(fd, &buffer, wanted)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            data.append(contentsOf: buffer[0..<count])
        }
        return data
    }

    // MARK: - Writing files

    /// Puts a copy of the regular file `source` at `destination` (inside `root`), replacing
    /// whatever is there. The destination folder is opened with `openDirectory(repair: true)`;
    /// the copy is written to a new file created with `O_CREAT | O_EXCL | O_NOFOLLOW` under a random
    /// name in that folder and renamed over the destination with `renameat`, so a link planted at
    /// the destination is replaced, never followed. `source` must be a regular file and is opened
    /// with `O_NOFOLLOW | O_NONBLOCK` (a link, FIFO or device as the source is refused).
    public static func replaceItem(at destination: URL, withCopyOf source: URL, inside root: URL,
                                   mode: mode_t = 0o644) throws {
        let name = destination.lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else {
            throw DecanterError.unsupported("invalid destination \(destination.path)")
        }
        let input = open(source.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard input >= 0 else {
            throw DecanterError.unsupported("cannot read \(source.path) (error \(errno)); it must be a regular file, not a link")
        }
        defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
            throw DecanterError.unsupported("\(source.path) is not a regular file")
        }

        let folder = try openDirectory(destination.deletingLastPathComponent(), inside: root, repair: true)
        defer { close(folder) }
        let temporary = ".decanter-\(UUID().uuidString).tmp"
        let output = openat(folder, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard output >= 0 else {
            throw DecanterError.unsupported("cannot write into \(destination.deletingLastPathComponent().path) (error \(errno))")
        }
        var failure: String? = nil
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        copying: while true {
            let count = read(input, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                failure = "read error \(errno)"
                break
            }
            if count == 0 { break }
            var written = 0
            while written < count {
                let result = buffer.withUnsafeBytes { raw in
                    write(output, raw.baseAddress! + written, count - written)
                }
                if result < 0 {
                    if errno == EINTR { continue }
                    failure = "write error \(errno)"
                    break copying
                }
                written += result
            }
        }
        _ = fchmod(output, mode)
        close(output)
        if failure == nil && renameat(folder, temporary, folder, name) != 0 {
            // rename(2) cannot replace a folder with a file: remove what is there, then retry.
            if fileType(name, in: folder) == mode_t(S_IFDIR) {
                removeTree(name, in: folder)
            }
            if renameat(folder, temporary, folder, name) != 0 {
                failure = "cannot write \(destination.path) (error \(errno))"
            }
        }
        if let failure = failure {
            _ = unlinkat(folder, temporary, 0)
            throw DecanterError.unsupported(failure)
        }
    }

    /// Removes `url` (inside `root`): a link is removed as a link, a folder recursively without
    /// following any link inside it. Nothing happens when a folder on the way is a link (someone
    /// swapped one in) or `url` is not lexically inside `root`.
    public static func removeItem(_ url: URL, inside root: URL) {
        let name = url.lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", relativeComponents(of: url, below: root)?.isEmpty == false,
              let folder = try? openDirectory(url.deletingLastPathComponent(), inside: root, repair: false) else {
            return
        }
        defer { close(folder) }
        removeTree(name, in: folder)
    }

    /// Removes every entry of the folder `url` (inside `root`) whose name starts with `prefix`.
    public static func removeEntries(withPrefix prefix: String, in url: URL, inside root: URL) {
        guard let folder = try? openDirectory(url, inside: root, repair: false) else { return }
        defer { close(folder) }
        for name in entries(of: folder) where name.hasPrefix(prefix) {
            removeTree(name, in: folder)
        }
    }

    /// Copies the folder `source` to `destination` (which must not exist yet) without ever
    /// following a link: folders and regular files are copied, links are re-created as links
    /// with the same text, and anything else (FIFOs, devices, sockets) is skipped. Used to
    /// duplicate bottles whose contents a program may have prepared to trap a plain copy.
    public static func copyTree(from source: URL, to destination: URL) throws {
        let input = open(PathMapper.normalize(source.standardizedFileURL.path), directoryFlags)
        guard input >= 0 else {
            throw DecanterError.unsupported("cannot open \(source.path) (error \(errno))")
        }
        defer { close(input) }
        let parentURL = destination.deletingLastPathComponent()
        let parent = open(PathMapper.normalize(parentURL.standardizedFileURL.path), directoryFlags)
        guard parent >= 0 else {
            throw DecanterError.unsupported("cannot open \(parentURL.path) (error \(errno))")
        }
        defer { close(parent) }
        try copyDirectory(input, into: parent, name: destination.lastPathComponent, depth: 0)
    }

    private static func copyDirectory(_ input: Int32, into parent: Int32, name: String, depth: Int) throws {
        guard depth < 128 else { throw DecanterError.unsupported("folder tree too deep to copy") }
        guard mkdirat(parent, name, 0o755) == 0 else {
            throw DecanterError.unsupported("cannot create \(name) (error \(errno))")
        }
        let output = openat(parent, name, directoryFlags)
        guard output >= 0 else { throw DecanterError.unsupported("cannot open \(name) (error \(errno))") }
        defer { close(output) }
        for entry in entries(of: input) {
            guard let type = fileType(entry, in: input) else { continue }
            switch type {
            case mode_t(S_IFDIR):
                let child = openat(input, entry, directoryFlags)
                guard child >= 0 else { continue }
                defer { close(child) }
                try copyDirectory(child, into: output, name: entry, depth: depth + 1)
            case mode_t(S_IFLNK):
                if let target = linkTarget(entry, in: input) {
                    _ = symlinkat(target, output, entry)
                }
            case mode_t(S_IFREG):
                try copyFile(entry, from: input, to: output)
            default:
                continue
            }
        }
    }

    private static func copyFile(_ name: String, from input: Int32, to output: Int32) throws {
        let source = openat(input, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard source >= 0 else { return }
        defer { close(source) }
        var info = stat()
        guard fstat(source, &info) == 0, (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { return }
        let mode = info.st_mode & 0o777
        let target = openat(output, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, mode)
        guard target >= 0 else {
            throw DecanterError.unsupported("cannot create \(name) (error \(errno))")
        }
        defer { close(target) }
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = read(source, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { break }
            var written = 0
            while written < count {
                let result = buffer.withUnsafeBytes { raw in
                    write(target, raw.baseAddress! + written, count - written)
                }
                if result < 0 {
                    if errno == EINTR { continue }
                    throw DecanterError.unsupported("cannot copy \(name) (error \(errno))")
                }
                written += result
            }
        }
        _ = fchmod(target, mode)
    }
}
