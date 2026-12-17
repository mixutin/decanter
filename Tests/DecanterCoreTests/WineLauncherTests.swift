import XCTest
@testable import DecanterCore

final class WineLauncherTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-launcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeBottle(withZDrive: Bool) throws -> Bottle {
        let bottle = Bottle(name: "B", url: root.appendingPathComponent("bottle", isDirectory: true))
        let fm = FileManager.default
        let dosdevices = bottle.prefixURL.appendingPathComponent("dosdevices", isDirectory: true)
        try fm.createDirectory(at: bottle.driveC, withIntermediateDirectories: true)
        try fm.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("c:").path,
                                  withDestinationPath: "../drive_c")
        if withZDrive {
            try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("z:").path,
                                      withDestinationPath: "/")
        }
        return bottle
    }

    private func makeOutsideFile() throws -> URL {
        let file = root.appendingPathComponent("Downloads/setup.msi")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("installer".utf8).write(to: file)
        return file
    }

    func testOutsideFileIsUsedDirectlyWhenZExists() throws {
        let bottle = try makeBottle(withZDrive: true)
        let file = try makeOutsideFile()
        XCTAssertEqual(try WineLauncher.stagedProgramURL(file, in: bottle), file)
    }

    func testOutsideFileIsCopiedIntoDriveCWhenIsolated() throws {
        let bottle = try makeBottle(withZDrive: false)
        let file = try makeOutsideFile()
        let staged = try WineLauncher.stagedProgramURL(file, in: bottle)
        XCTAssertEqual(staged, WineLauncher.stagingFolder(for: bottle).appendingPathComponent("setup.msi"))
        XCTAssertEqual(try Data(contentsOf: staged), Data("installer".utf8))

        let args = WineLauncher.wineArguments(forProgramAt: staged, arguments: ["/qn"], prefix: bottle.prefixURL)
        XCTAssertEqual(args, ["msiexec", "/i", "C:\\users\\Public\\Downloads\\Decanter\\setup.msi", "/qn"])

        // Staging again replaces the earlier copy.
        try Data("newer".utf8).write(to: file)
        XCTAssertEqual(try Data(contentsOf: try WineLauncher.stagedProgramURL(file, in: bottle)),
                       Data("newer".utf8))
    }

    func testFileInsideDriveCIsNotCopied() throws {
        let bottle = try makeBottle(withZDrive: false)
        let inside = bottle.driveC.appendingPathComponent("Program Files/App/app.exe")
        try FileManager.default.createDirectory(at: inside.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data().write(to: inside)
        XCTAssertEqual(try WineLauncher.stagedProgramURL(inside, in: bottle), inside)
    }

    func testMachOARM64Detection() {
        // Thin arm64 Mach-O: MH_MAGIC_64 + CPU_TYPE_ARM64, little-endian.
        XCTAssertTrue(WineLauncher.machOContainsARM64([0xCF, 0xFA, 0xED, 0xFE, 0x0C, 0x00, 0x00, 0x01]))
        // Thin x86_64 Mach-O.
        XCTAssertFalse(WineLauncher.machOContainsARM64([0xCF, 0xFA, 0xED, 0xFE, 0x07, 0x00, 0x00, 0x01]))
        // Universal binary with x86_64 then arm64 slices (big-endian fat header, 20-byte entries).
        var fat: [UInt8] = [0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0x02]
        fat += [0x01, 0x00, 0x00, 0x07] + [UInt8](repeating: 0, count: 16)
        fat += [0x01, 0x00, 0x00, 0x0C] + [UInt8](repeating: 0, count: 16)
        XCTAssertTrue(WineLauncher.machOContainsARM64(fat))
        // A shell script.
        XCTAssertFalse(WineLauncher.machOContainsARM64(Array("#!/bin/sh\n".utf8)))
        XCTAssertFalse(WineLauncher.machOContainsARM64([]))
    }
}
