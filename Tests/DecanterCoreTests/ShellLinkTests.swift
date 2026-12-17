import XCTest
@testable import DecanterCore

/// Builds minimal MS-SHLLINK files in memory.
enum ShellLinkFixture {
    static let clsid: [UInt8] = [0x01, 0x14, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
                                 0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46]

    static func make(localBasePath: String? = nil,
                     commonPathSuffix: String = "",
                     unicodeLinkInfo: Bool = false,
                     idList: [UInt8]? = nil,
                     name: String? = nil,
                     relativePath: String? = nil,
                     workingDirectory: String? = nil,
                     arguments: String? = nil,
                     iconLocation: String? = nil,
                     unicodeStrings: Bool = true) -> Data {
        var flags: UInt32 = 0
        if idList != nil { flags |= 0x1 }
        if localBasePath != nil { flags |= 0x2 }
        if name != nil { flags |= 0x4 }
        if relativePath != nil { flags |= 0x8 }
        if workingDirectory != nil { flags |= 0x10 }
        if arguments != nil { flags |= 0x20 }
        if iconLocation != nil { flags |= 0x40 }
        if unicodeStrings { flags |= 0x80 }

        var out: [UInt8] = []
        // ShellLinkHeader (0x4C bytes)
        append32(&out, 0x4C)
        out += clsid
        append32(&out, flags)
        out += [UInt8](repeating: 0, count: 0x4C - out.count)

        if let idList = idList {
            append16(&out, UInt16(idList.count))
            out += idList
        }

        if let base = localBasePath {
            out += linkInfo(base: base, suffix: commonPathSuffix, unicode: unicodeLinkInfo)
        }

        for value in [name, relativePath, workingDirectory, arguments, iconLocation] {
            guard let value = value else { continue }
            if unicodeStrings {
                let units = Array(value.utf16)
                append16(&out, UInt16(units.count))
                for unit in units { append16(&out, unit) }
            } else {
                let bytes = Array(value.data(using: .isoLatin1) ?? Data())
                append16(&out, UInt16(bytes.count))
                out += bytes
            }
        }
        append32(&out, 0) // terminal block
        return Data(out)
    }

    static func linkInfo(base: String, suffix: String, unicode: Bool) -> [UInt8] {
        let headerSize = unicode ? 0x24 : 0x1C
        let volumeID: [UInt8] = {
            var v: [UInt8] = []
            append32(&v, 0x11)   // VolumeIDSize
            append32(&v, 3)      // DriveType fixed
            append32(&v, 0x1234) // serial
            append32(&v, 0x10)   // VolumeLabelOffset
            v.append(0)          // empty label
            return v
        }()
        let ansiBase = Array(base.data(using: .isoLatin1) ?? Data()) + [0]
        let ansiSuffix = Array(suffix.data(using: .isoLatin1) ?? Data()) + [0]
        var unicodeBase: [UInt8] = []
        var unicodeSuffix: [UInt8] = []
        if unicode {
            for unit in base.utf16 { append16(&unicodeBase, unit) }
            append16(&unicodeBase, 0)
            for unit in suffix.utf16 { append16(&unicodeSuffix, unit) }
            append16(&unicodeSuffix, 0)
        }
        let volumeOffset = headerSize
        let baseOffset = volumeOffset + volumeID.count
        let suffixOffset = baseOffset + ansiBase.count
        let unicodeBaseOffset = suffixOffset + ansiSuffix.count
        let unicodeSuffixOffset = unicodeBaseOffset + unicodeBase.count
        let total = unicodeSuffixOffset + unicodeSuffix.count

        var out: [UInt8] = []
        append32(&out, UInt32(total))
        append32(&out, UInt32(headerSize))
        append32(&out, 0x1) // VolumeIDAndLocalBasePath
        append32(&out, UInt32(volumeOffset))
        append32(&out, UInt32(baseOffset))
        append32(&out, 0) // CommonNetworkRelativeLinkOffset
        append32(&out, UInt32(suffixOffset))
        if unicode {
            append32(&out, UInt32(unicodeBaseOffset))
            append32(&out, UInt32(unicodeSuffixOffset))
        }
        out += volumeID
        out += ansiBase
        out += ansiSuffix
        out += unicodeBase
        out += unicodeSuffix
        return out
    }

    static func append16(_ out: inout [UInt8], _ value: UInt16) {
        out.append(UInt8(value & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
    }

    static func append32(_ out: inout [UInt8], _ value: UInt32) {
        out.append(UInt8(value & 0xFF))
        out.append(UInt8((value >> 8) & 0xFF))
        out.append(UInt8((value >> 16) & 0xFF))
        out.append(UInt8((value >> 24) & 0xFF))
    }
}

final class ShellLinkTests: XCTestCase {
    func testLinkInfoAndUnicodeStrings() throws {
        let data = ShellLinkFixture.make(
            localBasePath: "C:\\Program Files\\App\\app.exe",
            idList: [1, 2, 3, 4, 5, 6, 7, 8],
            name: "My App",
            workingDirectory: "C:\\Program Files\\App",
            arguments: "--fast \"x y\"",
            iconLocation: "C:\\Program Files\\App\\app.ico")
        let link = try ShellLink(data: data)
        XCTAssertEqual(link.targetPath, "C:\\Program Files\\App\\app.exe")
        XCTAssertEqual(link.name, "My App")
        XCTAssertEqual(link.workingDirectory, "C:\\Program Files\\App")
        XCTAssertEqual(link.arguments, "--fast \"x y\"")
        XCTAssertEqual(link.iconLocation, "C:\\Program Files\\App\\app.ico")
        XCTAssertNil(link.relativePath)
    }

    func testCommonPathSuffixIsAppended() throws {
        let data = ShellLinkFixture.make(localBasePath: "C:\\Games\\", commonPathSuffix: "game.exe")
        XCTAssertEqual(try ShellLink(data: data).targetPath, "C:\\Games\\game.exe")
    }

    func testUnicodeLinkInfoPreferred() throws {
        let data = ShellLinkFixture.make(localBasePath: "C:\\Spiele\\Größe\\spiel.exe",
                                         unicodeLinkInfo: true)
        XCTAssertEqual(try ShellLink(data: data).targetPath, "C:\\Spiele\\Größe\\spiel.exe")
    }

    func testAnsiStringsAndRelativePathFallback() throws {
        let data = ShellLinkFixture.make(name: "Café",
                                         relativePath: "..\\..\\Program Files\\App\\app.exe",
                                         arguments: "-w",
                                         unicodeStrings: false)
        let link = try ShellLink(data: data)
        XCTAssertEqual(link.targetPath, "..\\..\\Program Files\\App\\app.exe")
        XCTAssertEqual(link.relativePath, "..\\..\\Program Files\\App\\app.exe")
        XCTAssertEqual(link.name, "Café")
        XCTAssertEqual(link.arguments, "-w")
        XCTAssertNil(link.workingDirectory)
    }

    func testNoTargetAtAll() throws {
        let link = try ShellLink(data: ShellLinkFixture.make(name: "Nothing"))
        XCTAssertNil(link.targetPath)
        XCTAssertEqual(link.name, "Nothing")
    }

    func testRejectsBadHeader() {
        var bytes = [UInt8](ShellLinkFixture.make(localBasePath: "C:\\a.exe"))
        bytes[4] = 0xFF // corrupt CLSID
        XCTAssertThrowsError(try ShellLink(data: Data(bytes)))

        var sized = [UInt8](ShellLinkFixture.make(localBasePath: "C:\\a.exe"))
        sized[0] = 0x4D // wrong header size
        XCTAssertThrowsError(try ShellLink(data: Data(sized)))

        XCTAssertThrowsError(try ShellLink(data: Data()))
        XCTAssertThrowsError(try ShellLink(data: Data([0x4C, 0, 0, 0])))
    }

    func testTruncatedDataThrowsWithoutCrashing() {
        let full = ShellLinkFixture.make(localBasePath: "C:\\Program Files\\App\\app.exe",
                                         idList: [9, 9, 9],
                                         name: "My App",
                                         arguments: "abc")
        // Every prefix must either parse or throw; none may crash.
        for length in stride(from: 0, to: full.count, by: 1) {
            _ = try? ShellLink(data: full.prefix(length))
        }
        XCTAssertThrowsError(try ShellLink(data: full.prefix(0x4C + 4)))
    }

    func testReadsFromFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-lnk-\(UUID().uuidString).lnk")
        defer { try? FileManager.default.removeItem(at: url) }
        try ShellLinkFixture.make(localBasePath: "C:\\x\\y.exe").write(to: url)
        XCTAssertEqual(try ShellLink(url: url).targetPath, "C:\\x\\y.exe")
    }
}
