import XCTest
@testable import DecanterCore

final class ProgramScannerTests: XCTestCase {
    private var root: URL!
    private var bottle: Bottle!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-scanner-\(UUID().uuidString)", isDirectory: true)
        bottle = Bottle(name: "Scan", url: root)
        try FileManager.default.createDirectory(at: bottle.driveC, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func touch(_ relative: String) throws {
        let url = bottle.driveC.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try PEFixture.make(machine: 0x8664, magic: 0x20b, subsystem: 2).write(to: url)
    }

    private func writeLink(_ relative: String, data: Data) throws {
        let url = bottle.driveC.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: url)
    }

    func testEmptyBottle() {
        XCTAssertEqual(ProgramScanner().scan(bottle: bottle), [])
    }

    func testMissingPrefixDoesNotThrow() {
        let missing = Bottle(name: "Missing", url: root.appendingPathComponent("nope", isDirectory: true))
        XCTAssertEqual(ProgramScanner().scan(bottle: missing), [])
    }

    func testProgramFilesScanAndExclusions() throws {
        try touch("Program Files/Vendor/App/app.exe")
        try touch("Program Files/Vendor/App/unins000.exe")
        try touch("Program Files/Vendor/App/Setup.exe")
        try touch("Program Files/Vendor/App/CrashReporter.exe")
        try touch("Program Files/Vendor/App/readme.txt")
        try touch("Program Files/Vendor/App/Too/Deep/deep.exe")
        try touch("Program Files/top.exe")
        try touch("Program Files/Common Files/system/builtin.exe")
        try touch("Program Files (x86)/Tool/tool.exe")

        let programs = ProgramScanner().scan(bottle: bottle)
        XCTAssertEqual(programs.map { $0.name }, ["app", "tool", "top"])
        XCTAssertTrue(programs.allSatisfy { $0.source == .programFiles })
        let app = try XCTUnwrap(programs.first)
        XCTAssertEqual(app.windowsPath, "C:\\Program Files\\Vendor\\App\\app.exe")
        XCTAssertTrue(FileManager.default.fileExists(atPath: app.hostURL.path))
        XCTAssertEqual(programs[1].windowsPath, "C:\\Program Files (x86)\\Tool\\tool.exe")
    }

    func testShortcutsWinAndAreDeduplicated() throws {
        try touch("Program Files/Vendor/App/app.exe")
        try touch("Program Files (x86)/Tool/tool.exe")
        try writeLink("ProgramData/Microsoft/Windows/Start Menu/Programs/Vendor/My App.lnk",
                      data: ShellLinkFixture.make(localBasePath: "C:\\Program Files\\Vendor\\App\\app.exe"))
        // Points at something that does not exist: skipped.
        try writeLink("ProgramData/Microsoft/Windows/Start Menu/Programs/Ghost.lnk",
                      data: ShellLinkFixture.make(localBasePath: "C:\\Program Files\\Ghost\\ghost.exe"))
        // Not an .exe: skipped.
        try touch("Program Files/Docs/manual.exe.txt")
        try writeLink("users/alice/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/Manual.lnk",
                      data: ShellLinkFixture.make(localBasePath: "C:\\Program Files\\Docs\\manual.exe.txt"))
        // Per-user shortcut with a relative target.
        try writeLink("users/alice/AppData/Roaming/Microsoft/Windows/Start Menu/Programs/Tool.lnk",
                      data: ShellLinkFixture.make(
                        relativePath: "..\\..\\..\\..\\..\\..\\..\\..\\Program Files (x86)\\Tool\\tool.exe"))
        // Uninstaller shortcut: excluded.
        try touch("Program Files/Vendor/App/uninstall.exe")
        try writeLink("ProgramData/Microsoft/Windows/Start Menu/Programs/Vendor/Uninstall.lnk",
                      data: ShellLinkFixture.make(localBasePath: "C:\\Program Files\\Vendor\\App\\uninstall.exe"))
        // Garbage .lnk: skipped.
        try writeLink("ProgramData/Microsoft/Windows/Start Menu/Programs/Broken.lnk", data: Data([1, 2, 3]))

        let programs = ProgramScanner().scan(bottle: bottle)
        XCTAssertEqual(programs.map { $0.name }, ["My App", "Tool"])
        XCTAssertEqual(programs.map { $0.source }, [.startMenu, .startMenu])
        XCTAssertEqual(programs[0].id, "c:\\program files\\vendor\\app\\app.exe")
        XCTAssertEqual(programs[1].windowsPath, "C:\\Program Files (x86)\\Tool\\tool.exe")
    }

    func testExclusionRules() {
        XCTAssertTrue(ProgramScanner.isExcluded(fileName: "unins000.exe"))
        XCTAssertTrue(ProgramScanner.isExcluded(fileName: "Uninstall.exe"))
        XCTAssertTrue(ProgramScanner.isExcluded(fileName: "GameSetup.exe"))
        XCTAssertTrue(ProgramScanner.isExcluded(fileName: "UnityCrashHandler64.exe"))
        XCTAssertTrue(ProgramScanner.isExcluded(fileName: "AutoUpdate.exe"))
        XCTAssertTrue(ProgramScanner.isExcluded(fileName: "steamwebhelper.exe"))
        XCTAssertTrue(ProgramScanner.isExcluded(fileName: "vcredist_x64.exe"))
        XCTAssertTrue(ProgramScanner.isExcluded(fileName: "DXSETUP.exe"))
        XCTAssertFalse(ProgramScanner.isExcluded(fileName: "steam.exe"))
        XCTAssertFalse(ProgramScanner.isExcluded(fileName: "notepad++.exe"))
    }
}
