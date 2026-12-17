import Foundation

/// Minimal MS-SHLLINK (.lnk) reader: extracts the target path. Pure.
public struct ShellLink: Sendable {
    /// LinkInfo LocalBasePath (+ CommonPathSuffix); falls back to `relativePath` when the link
    /// has no local LinkInfo path.
    public var targetPath: String?
    /// StringData COMMAND_LINE_ARGUMENTS
    public var arguments: String?
    /// StringData WORKING_DIR
    public var workingDirectory: String?
    /// StringData NAME_STRING
    public var name: String?
    /// StringData RELATIVE_PATH (relative to the .lnk file's folder).
    public var relativePath: String?
    /// StringData ICON_LOCATION
    public var iconLocation: String?

    static let headerSize: UInt32 = 0x4C
    /// 00021401-0000-0000-C000-000000000046 in on-disk (mixed-endian GUID) byte order.
    static let linkCLSID: [UInt8] = [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
                                     0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]

    struct Flags {
        static let hasLinkTargetIDList: UInt32 = 0x1
        static let hasLinkInfo: UInt32 = 0x2
        static let hasName: UInt32 = 0x4
        static let hasRelativePath: UInt32 = 0x8
        static let hasWorkingDir: UInt32 = 0x10
        static let hasArguments: UInt32 = 0x20
        static let hasIconLocation: UInt32 = 0x40
        static let isUnicode: UInt32 = 0x80
    }

    /// Largest .lnk `init(url:)` will read.
    static let maximumFileSize = 1 << 20

    public init(data: Data) throws {
        let reader = LittleEndianBytes(data)
        guard reader.u32(0) == ShellLink.headerSize,
              reader.slice(4, length: 16) == ShellLink.linkCLSID,
              let flags = reader.u32(0x14) else {
            throw DecanterError.invalidFile("not a Windows shortcut (.lnk)")
        }
        let unicode = (flags & Flags.isUnicode) != 0
        var offset = Int(ShellLink.headerSize)

        if (flags & Flags.hasLinkTargetIDList) != 0 {
            guard let idListSize = reader.u16(offset) else {
                throw DecanterError.invalidFile("truncated shortcut ID list")
            }
            offset += 2 + Int(idListSize)
        }

        var linkInfoPath: String? = nil
        if (flags & Flags.hasLinkInfo) != 0 {
            let start = offset
            guard let linkInfoSize = reader.u32(start), linkInfoSize >= 0x1C,
                  reader.has(start, length: Int(linkInfoSize)) else {
                throw DecanterError.invalidFile("truncated shortcut LinkInfo")
            }
            linkInfoPath = ShellLink.parseLinkInfo(reader, start: start, size: Int(linkInfoSize))
            offset = start + Int(linkInfoSize)
        }

        // StringData, in the order the format defines.
        var strings: [UInt32: String] = [:]
        let order: [UInt32] = [Flags.hasName, Flags.hasRelativePath, Flags.hasWorkingDir,
                               Flags.hasArguments, Flags.hasIconLocation]
        for flag in order where (flags & flag) != 0 {
            guard let count = reader.u16(offset) else {
                throw DecanterError.invalidFile("truncated shortcut string data")
            }
            offset += 2
            let characters = Int(count)
            let value: String?
            if unicode {
                value = reader.utf16String(offset, units: characters)
                offset += characters * 2
            } else {
                value = reader.latin1String(offset, length: characters)
                offset += characters
            }
            guard let string = value else {
                throw DecanterError.invalidFile("truncated shortcut string data")
            }
            strings[flag] = string
        }

        let relative = ShellLink.nonEmpty(strings[Flags.hasRelativePath])
        name = ShellLink.nonEmpty(strings[Flags.hasName])
        relativePath = relative
        workingDirectory = ShellLink.nonEmpty(strings[Flags.hasWorkingDir])
        arguments = ShellLink.nonEmpty(strings[Flags.hasArguments])
        iconLocation = ShellLink.nonEmpty(strings[Flags.hasIconLocation])
        targetPath = ShellLink.nonEmpty(linkInfoPath) ?? relative
    }

    public init(url: URL) throws {
        // Never blocks on a FIFO or device planted in a prefix: regular files only.
        let data: Data
        do {
            data = try SafePath.readRegularFile(url, maxBytes: ShellLink.maximumFileSize, followLinks: false)
        } catch {
            throw DecanterError.invalidFile("cannot read \(url.lastPathComponent)")
        }
        try self.init(data: data)
    }

    /// LocalBasePath + CommonPathSuffix, preferring the Unicode variants when present.
    /// Returns nil when the link has no local path (e.g. network-only links) or an offset is bad.
    static func parseLinkInfo(_ reader: LittleEndianBytes, start: Int, size: Int) -> String? {
        guard let headerSize = reader.u32(start + 4),
              let linkInfoFlags = reader.u32(start + 8) else { return nil }
        // VolumeIDAndLocalBasePath
        guard (linkInfoFlags & 0x1) != 0 else { return nil }

        func within(_ relative: UInt32) -> Int? {
            let value = Int(relative)
            guard value > 0, value < size else { return nil }
            return start + value
        }

        var base: String? = nil
        var suffix: String? = nil
        if headerSize >= 0x24 {
            if let o = reader.u32(start + 28), let at = within(o) {
                base = reader.utf16CString(at)
            }
            if let o = reader.u32(start + 32), let at = within(o) {
                suffix = reader.utf16CString(at)
            }
        }
        if base == nil || base == "" {
            if let o = reader.u32(start + 16), let at = within(o) {
                base = reader.cString(at)
            }
        }
        if suffix == nil || suffix == "" {
            if let o = reader.u32(start + 24), let at = within(o) {
                suffix = reader.cString(at)
            }
        }
        guard let basePath = base, !basePath.isEmpty else { return nil }
        return basePath + (suffix ?? "")
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let s = s, !s.isEmpty else { return nil }
        return s
    }
}
