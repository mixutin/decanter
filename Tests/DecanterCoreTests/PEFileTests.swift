import XCTest
@testable import DecanterCore

/// Builds minimal PE images in memory.
enum PEFixture {
    static func make(machine: UInt16, magic: UInt16, subsystem: UInt16,
                     peOffset: UInt32 = 0x80, length: Int = 0x200) -> Data {
        var bytes = [UInt8](repeating: 0, count: length)
        bytes[0] = 0x4D // M
        bytes[1] = 0x5A // Z
        put32(&bytes, 0x3C, peOffset)
        let pe = Int(peOffset)
        bytes[pe] = 0x50 // P
        bytes[pe + 1] = 0x45 // E
        put16(&bytes, pe + 4, machine)
        put16(&bytes, pe + 20, magic == 0x20b ? 240 : 224) // SizeOfOptionalHeader
        let optional = pe + 24
        put16(&bytes, optional, magic)
        put16(&bytes, optional + 68, subsystem)
        return Data(bytes)
    }

    static func put16(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt16) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
    }

    static func put32(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt32) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }
}

final class PEFileTests: XCTestCase {
    func testAmd64Gui() throws {
        let pe = try PEFile(data: PEFixture.make(machine: 0x8664, magic: 0x20b, subsystem: 2))
        XCTAssertEqual(pe.machine, .amd64)
        XCTAssertEqual(pe.subsystem, .gui)
        XCTAssertTrue(pe.is64Bit)
    }

    func testI386Console() throws {
        let pe = try PEFile(data: PEFixture.make(machine: 0x14c, magic: 0x10b, subsystem: 3))
        XCTAssertEqual(pe.machine, .i386)
        XCTAssertEqual(pe.subsystem, .console)
        XCTAssertFalse(pe.is64Bit)
    }

    func testArm64AndOtherSubsystem() throws {
        let pe = try PEFile(data: PEFixture.make(machine: 0xaa64, magic: 0x20b, subsystem: 10))
        XCTAssertEqual(pe.machine, .arm64)
        XCTAssertEqual(pe.subsystem, .other)
    }

    func testUnknownMachine() throws {
        let pe = try PEFile(data: PEFixture.make(machine: 0x1234, magic: 0x10b, subsystem: 2))
        XCTAssertEqual(pe.machine, .unknown)
    }

    func testOddPEOffsetDoesNotCrash() throws {
        let pe = try PEFile(data: PEFixture.make(machine: 0x8664, magic: 0x20b, subsystem: 2, peOffset: 0x81))
        XCTAssertEqual(pe.machine, .amd64)
    }

    func testRejectsMissingMZ() {
        var data = PEFixture.make(machine: 0x8664, magic: 0x20b, subsystem: 2)
        data[0] = 0x00
        XCTAssertThrowsError(try PEFile(data: data))
    }

    func testRejectsMissingPESignature() {
        var data = PEFixture.make(machine: 0x8664, magic: 0x20b, subsystem: 2)
        data[0x81] = 0x00
        XCTAssertThrowsError(try PEFile(data: data))
    }

    func testRejectsBadMagic() {
        let data = PEFixture.make(machine: 0x8664, magic: 0x999, subsystem: 2)
        XCTAssertThrowsError(try PEFile(data: data))
    }

    func testRejectsTruncatedAndHugeOffsets() {
        XCTAssertThrowsError(try PEFile(data: Data()))
        XCTAssertThrowsError(try PEFile(data: Data([0x4D, 0x5A])))
        let full = PEFixture.make(machine: 0x8664, magic: 0x20b, subsystem: 2)
        XCTAssertThrowsError(try PEFile(data: full.prefix(0x80 + 30)))

        var huge = [UInt8](full)
        PEFixture.put32(&huge, 0x3C, 0xFFFF_FFF0)
        XCTAssertThrowsError(try PEFile(data: Data(huge)))
        PEFixture.put32(&huge, 0x3C, 0x7FFF_FFFF)
        XCTAssertThrowsError(try PEFile(data: Data(huge)))
    }

    func testReadsFromFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-pe-\(UUID().uuidString).exe")
        defer { try? FileManager.default.removeItem(at: url) }
        var data = PEFixture.make(machine: 0x14c, magic: 0x10b, subsystem: 2)
        data.append(Data(repeating: 0xAB, count: 10_000))
        try data.write(to: url)
        let pe = try PEFile(url: url)
        XCTAssertEqual(pe.machine, .i386)
        XCTAssertEqual(pe.subsystem, .gui)
    }

    func testMissingFileThrows() {
        let url = URL(fileURLWithPath: "/nonexistent-\(UUID().uuidString).exe")
        XCTAssertThrowsError(try PEFile(url: url))
    }
}
