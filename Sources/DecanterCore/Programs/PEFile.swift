import Foundation

public enum PEMachine: String, Sendable { case i386, amd64, arm64, unknown }
public enum PESubsystem: String, Sendable { case gui, console, other }

/// Bounds-checked little-endian reader over a byte array. Every accessor returns nil instead
/// of trapping when the requested range is outside the buffer. Values are assembled byte by
/// byte, so there are no unaligned loads.
struct LittleEndianBytes {
    let bytes: [UInt8]

    init(_ data: Data) {
        self.bytes = [UInt8](data)
    }

    var count: Int { bytes.count }

    func has(_ offset: Int, length: Int) -> Bool {
        guard offset >= 0, length >= 0 else { return false }
        // offset and length come from at most 32-bit fields, so this cannot overflow Int64.
        return offset <= bytes.count - length
    }

    func u8(_ offset: Int) -> UInt8? {
        guard has(offset, length: 1) else { return nil }
        return bytes[offset]
    }

    func u16(_ offset: Int) -> UInt16? {
        guard has(offset, length: 2) else { return nil }
        return UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }

    func u32(_ offset: Int) -> UInt32? {
        guard has(offset, length: 4) else { return nil }
        let b0 = UInt32(bytes[offset])
        let b1 = UInt32(bytes[offset + 1]) << 8
        let b2 = UInt32(bytes[offset + 2]) << 16
        let b3 = UInt32(bytes[offset + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    func slice(_ offset: Int, length: Int) -> [UInt8]? {
        guard has(offset, length: length) else { return nil }
        return Array(bytes[offset..<(offset + length)])
    }

    /// NUL-terminated single-byte string (Windows-1252 approximated as ISO Latin-1).
    func cString(_ offset: Int) -> String? {
        guard has(offset, length: 1) else { return nil }
        var end = offset
        while end < bytes.count && bytes[end] != 0 { end += 1 }
        let raw = Array(bytes[offset..<end])
        return String(bytes: raw, encoding: .isoLatin1)
    }

    /// NUL-terminated UTF-16LE string.
    func utf16CString(_ offset: Int) -> String? {
        guard has(offset, length: 2) else { return nil }
        var units: [UInt16] = []
        var position = offset
        while let unit = u16(position), unit != 0 {
            units.append(unit)
            position += 2
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// `count` UTF-16LE code units starting at `offset`.
    func utf16String(_ offset: Int, units count: Int) -> String? {
        guard count >= 0, has(offset, length: count * 2) else { return nil }
        var units: [UInt16] = []
        units.reserveCapacity(count)
        var index = 0
        while index < count {
            guard let unit = u16(offset + index * 2) else { return nil }
            units.append(unit)
            index += 1
        }
        return String(decoding: units, as: UTF16.self)
    }

    /// `count` single-byte characters starting at `offset`.
    func latin1String(_ offset: Int, length count: Int) -> String? {
        guard let raw = slice(offset, length: count) else { return nil }
        return String(bytes: raw, encoding: .isoLatin1)
    }
}

/// Minimal PE/COFF header reader. Pure; reads only the first 4 KiB.
public struct PEFile: Sendable {
    public var machine: PEMachine
    public var subsystem: PESubsystem
    /// PE32+ optional header magic 0x20b.
    public var is64Bit: Bool

    /// Number of bytes `init(url:)` reads.
    static let headerReadLength = 4096

    public init(data: Data) throws {
        let reader = LittleEndianBytes(data)
        guard reader.count >= 0x40, reader.u8(0) == 0x4D, reader.u8(1) == 0x5A else {
            throw DecanterError.invalidFile("not a Windows executable (missing MZ header)")
        }
        guard let lfanew = reader.u32(0x3C) else {
            throw DecanterError.invalidFile("truncated DOS header")
        }
        guard lfanew <= UInt32(Int32.max) else {
            throw DecanterError.invalidFile("invalid PE header offset")
        }
        let pe = Int(lfanew)
        guard reader.u8(pe) == 0x50, reader.u8(pe + 1) == 0x45,
              reader.u8(pe + 2) == 0, reader.u8(pe + 3) == 0 else {
            throw DecanterError.invalidFile("missing PE signature")
        }
        guard let rawMachine = reader.u16(pe + 4) else {
            throw DecanterError.invalidFile("truncated COFF header")
        }
        let optionalHeader = pe + 24
        guard let magic = reader.u16(optionalHeader) else {
            throw DecanterError.invalidFile("missing optional header")
        }
        let wide: Bool
        switch magic {
        case 0x10b: wide = false
        case 0x20b: wide = true
        default:
            throw DecanterError.invalidFile("unknown optional header magic")
        }
        guard let rawSubsystem = reader.u16(optionalHeader + 68) else {
            throw DecanterError.invalidFile("truncated optional header")
        }

        switch rawMachine {
        case 0x14c: machine = .i386
        case 0x8664: machine = .amd64
        case 0xaa64: machine = .arm64
        default: machine = .unknown
        }
        switch rawSubsystem {
        case 2: subsystem = .gui
        case 3: subsystem = .console
        default: subsystem = .other
        }
        is64Bit = wide
    }

    public init(url: URL) throws {
        // Never blocks on a FIFO or device planted in a prefix: regular files only.
        let data: Data
        do {
            data = try SafePath.readRegularFile(url, maxBytes: PEFile.headerReadLength, followLinks: true)
        } catch {
            throw DecanterError.invalidFile("cannot read \(url.lastPathComponent)")
        }
        try self.init(data: data)
    }
}
