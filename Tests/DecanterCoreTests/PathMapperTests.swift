import XCTest
@testable import DecanterCore

final class PathMapperTests: XCTestCase {
    private var root: URL!
    private var prefix: URL!
    private var dDrive: URL!

    override func setUpWithError() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory
            .appendingPathComponent("decanter-pathmapper-\(UUID().uuidString)", isDirectory: true)
        prefix = root.appendingPathComponent("prefix", isDirectory: true)
        dDrive = root.appendingPathComponent("ddrive", isDirectory: true)
        let dosdevices = prefix.appendingPathComponent("dosdevices", isDirectory: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/windows", isDirectory: true),
                               withIntermediateDirectories: true)
        try fm.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try fm.createDirectory(at: dDrive, withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("c:").path,
                                  withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("d:").path,
                                  withDestinationPath: dDrive.path)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func expected(_ url: URL) -> String {
        PathMapper.normalize(url.path)
    }

    func testDriveCViaSymlink() {
        let mapper = PathMapper(prefix: prefix)
        let url = mapper.hostURL(forWindowsPath: "C:\\Program Files\\App\\x.exe")
        XCTAssertEqual(url?.path, expected(prefix.appendingPathComponent("drive_c/Program Files/App/x.exe")))
    }

    func testLowercaseLetterAndForwardSlashes() {
        let mapper = PathMapper(prefix: prefix)
        let url = mapper.hostURL(forWindowsPath: "c:/windows/notepad.exe")
        XCTAssertEqual(url?.path, expected(prefix.appendingPathComponent("drive_c/windows/notepad.exe")))
    }

    func testDriveRoot() {
        let mapper = PathMapper(prefix: prefix)
        XCTAssertEqual(mapper.hostURL(forWindowsPath: "C:\\")?.path, expected(prefix.appendingPathComponent("drive_c")))
        XCTAssertEqual(mapper.hostURL(forWindowsPath: "C:")?.path, expected(prefix.appendingPathComponent("drive_c")))
    }

    func testDriveCWithoutSymlinkFallsBack() throws {
        try FileManager.default.removeItem(atPath: prefix.appendingPathComponent("dosdevices/c:").path)
        let mapper = PathMapper(prefix: prefix)
        XCTAssertEqual(mapper.hostURL(forWindowsPath: "C:\\a.exe")?.path,
                       expected(prefix.appendingPathComponent("drive_c/a.exe")))
    }

    func testAbsoluteSymlinkDrive() {
        let mapper = PathMapper(prefix: prefix)
        XCTAssertEqual(mapper.hostURL(forWindowsPath: "D:\\Games\\g.exe")?.path,
                       expected(dDrive.appendingPathComponent("Games/g.exe")))
    }

    func testZDefaultsToRoot() throws {
        // Wine's own z: → / link.
        try FileManager.default.createSymbolicLink(
            atPath: prefix.appendingPathComponent("dosdevices/z:").path, withDestinationPath: "/")
        let mapper = PathMapper(prefix: prefix)
        XCTAssertEqual(mapper.hostURL(forWindowsPath: "Z:\\Users\\me\\setup.exe")?.path, "/Users/me/setup.exe")
        XCTAssertEqual(mapper.hostURL(forWindowsPath: "z:\\")?.path, "/")
    }

    func testZFallsBackToRootOnlyWithoutDosdevices() throws {
        // dosdevices exists but has no z: link: the drive was removed (isolated bottle).
        let mapper = PathMapper(prefix: prefix)
        XCTAssertNil(mapper.hostURL(forWindowsPath: "Z:\\Users\\me\\setup.exe"))

        // No dosdevices at all (prefix not set up yet): Wine's default z: → /.
        try FileManager.default.removeItem(at: prefix.appendingPathComponent("dosdevices", isDirectory: true))
        XCTAssertEqual(mapper.hostURL(forWindowsPath: "Z:\\Users\\me\\setup.exe")?.path, "/Users/me/setup.exe")
    }

    func testIsInsideDriveC() {
        let mapper = PathMapper(prefix: prefix)
        XCTAssertTrue(mapper.isInsideDriveC(prefix.appendingPathComponent("drive_c/windows/x.exe")))
        XCTAssertTrue(mapper.isInsideDriveC(prefix.appendingPathComponent("drive_c")))
        XCTAssertFalse(mapper.isInsideDriveC(prefix.appendingPathComponent("drive_cx/x.exe")))
        XCTAssertFalse(mapper.isInsideDriveC(URL(fileURLWithPath: "/Users/me/setup.exe")))
    }

    func testRejectsNonAbsoluteAndUnknownDrives() {
        let mapper = PathMapper(prefix: prefix)
        XCTAssertNil(mapper.hostURL(forWindowsPath: "foo\\bar.exe"))
        XCTAssertNil(mapper.hostURL(forWindowsPath: "C:foo.exe"))
        XCTAssertNil(mapper.hostURL(forWindowsPath: "Q:\\x.exe"))
        XCTAssertNil(mapper.hostURL(forWindowsPath: ""))
        XCTAssertNil(mapper.hostURL(forWindowsPath: "1:\\x"))
    }

    func testWindowsPathInsideDriveC() {
        let mapper = PathMapper(prefix: prefix)
        let host = prefix.appendingPathComponent("drive_c/Program Files/App/x.exe")
        XCTAssertEqual(mapper.windowsPath(forHostURL: host), "C:\\Program Files\\App\\x.exe")
        XCTAssertEqual(mapper.windowsPath(forHostURL: prefix.appendingPathComponent("drive_c")), "C:\\")
    }

    func testWindowsPathOutsideDriveC() {
        let mapper = PathMapper(prefix: prefix)
        XCTAssertEqual(mapper.windowsPath(forHostURL: URL(fileURLWithPath: "/Users/me/setup.exe")),
                       "Z:\\Users\\me\\setup.exe")
        XCTAssertEqual(mapper.windowsPath(forHostURL: URL(fileURLWithPath: "/")), "Z:\\")
    }

    func testRoundTrip() {
        let mapper = PathMapper(prefix: prefix)
        let windows = "C:\\windows\\system32\\cmd.exe"
        guard let host = mapper.hostURL(forWindowsPath: windows) else {
            return XCTFail("no host URL")
        }
        XCTAssertEqual(mapper.windowsPath(forHostURL: host), windows)
    }

    func testNormalize() {
        XCTAssertEqual(PathMapper.normalize("/a/./b/../c//d/"), "/a/c/d")
        XCTAssertEqual(PathMapper.normalize("/.."), "/")
    }
}
