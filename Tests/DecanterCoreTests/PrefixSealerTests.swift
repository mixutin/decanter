import XCTest
@testable import DecanterCore

final class PrefixSealerTests: XCTestCase {
    private var root: URL!
    private var prefix: URL!
    private var outsideHome: URL!

    override func setUpWithError() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory
            .appendingPathComponent("decanter-sealer-\(UUID().uuidString)", isDirectory: true)
        prefix = root.appendingPathComponent("bottle/prefix", isDirectory: true)
        outsideHome = root.appendingPathComponent("home", isDirectory: true)

        // A prefix as stock Wine leaves it on a Mac.
        let dosdevices = prefix.appendingPathComponent("dosdevices", isDirectory: true)
        let user = prefix.appendingPathComponent("drive_c/users/alice", isDirectory: true)
        try fm.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try fm.createDirectory(at: user.appendingPathComponent("AppData/Roaming/Microsoft/Windows", isDirectory: true),
                               withIntermediateDirectories: true)
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_c/users/Public", isDirectory: true),
                               withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("c:").path, withDestinationPath: "../drive_c")
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("z:").path, withDestinationPath: "/")
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("d:").path, withDestinationPath: "/Volumes/USB")
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("com1").path, withDestinationPath: "/dev/null")
        // An extra drive that stays inside the bottle is fine.
        try fm.createDirectory(at: prefix.appendingPathComponent("drive_e", isDirectory: true), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: dosdevices.appendingPathComponent("e:").path, withDestinationPath: "../drive_e")

        for name in ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos"] {
            let real = outsideHome.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: real, withIntermediateDirectories: true)
            try Data("private".utf8).write(to: real.appendingPathComponent("secret.txt"))
            try fm.createSymbolicLink(at: user.appendingPathComponent(name), withDestinationURL: real)
        }
        try fm.createSymbolicLink(
            at: user.appendingPathComponent("AppData/Roaming/Microsoft/Windows/Templates"),
            withDestinationURL: outsideHome.appendingPathComponent("Documents"))
        // A link that stays inside the prefix is kept.
        try fm.createSymbolicLink(atPath: user.appendingPathComponent("Inside").path,
                                  withDestinationPath: "../Public")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var dosdevices: URL { prefix.appendingPathComponent("dosdevices", isDirectory: true) }
    private var user: URL { prefix.appendingPathComponent("drive_c/users/alice", isDirectory: true) }

    func testAuditReportsProblems() {
        let problems = PrefixSealer.audit(prefix: prefix)
        XCTAssertTrue(problems.contains { $0.contains("drive Z:") }, "\(problems)")
        XCTAssertTrue(problems.contains { $0.contains("drive D:") }, "\(problems)")
        XCTAssertTrue(problems.contains { $0.contains("device com1") }, "\(problems)")
        XCTAssertTrue(problems.contains { $0.contains("drive_c/users/alice/Desktop") }, "\(problems)")
        XCTAssertTrue(problems.contains { $0.contains("Templates") }, "\(problems)")
        XCTAssertFalse(problems.contains { $0.contains("drive C:") || $0.contains("drive E:") || $0.contains("Inside") })
        // audit changes nothing.
        XCTAssertTrue(SafePath.isSymlink(dosdevices.appendingPathComponent("z:")))
    }

    func testSealRemovesOutsideLinksAndKeepsC() throws {
        let changes = try PrefixSealer.seal(prefix: prefix)
        XCTAssertFalse(changes.isEmpty)
        let fm = FileManager.default

        for name in ["z:", "d:", "com1"] {
            XCTAssertFalse(SafePath.itemExists(dosdevices.appendingPathComponent(name)), name)
        }
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: dosdevices.appendingPathComponent("c:").path), "../drive_c")
        XCTAssertTrue(SafePath.isSymlink(dosdevices.appendingPathComponent("e:")))

        for name in ["Desktop", "Documents", "Downloads", "Music", "Pictures", "Videos"] {
            let folder = user.appendingPathComponent(name)
            XCTAssertTrue(SafePath.isRealDirectory(folder), name)
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: folder.path), [], name)
            // The Mac folder behind the old link is untouched.
            XCTAssertEqual(try Data(contentsOf: outsideHome.appendingPathComponent("\(name)/secret.txt")),
                           Data("private".utf8))
        }
        XCTAssertTrue(SafePath.isRealDirectory(user.appendingPathComponent("AppData/Roaming/Microsoft/Windows/Templates")))
        XCTAssertTrue(SafePath.isSymlink(user.appendingPathComponent("Inside")))

        // PathMapper no longer maps Z:.
        XCTAssertNil(PathMapper(prefix: prefix).hostURL(forWindowsPath: "Z:\\etc\\passwd"))
        XCTAssertEqual(PrefixSealer.audit(prefix: prefix), [])
    }

    func testSealIsIdempotent() throws {
        _ = try PrefixSealer.seal(prefix: prefix)
        XCTAssertEqual(try PrefixSealer.seal(prefix: prefix), [])
        XCTAssertEqual(PrefixSealer.audit(prefix: prefix), [])
    }

    func testSealRepointsDriveCAndRecreatesDosdevices() throws {
        let fm = FileManager.default
        let c = dosdevices.appendingPathComponent("c:")
        try fm.removeItem(at: c)
        try fm.createSymbolicLink(atPath: c.path, withDestinationPath: outsideHome.path)
        _ = try PrefixSealer.seal(prefix: prefix)
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: c.path), "../drive_c")

        // Without dosdevices Wine would recreate z: → /, so sealing puts the folder back.
        try fm.removeItem(at: dosdevices)
        _ = try PrefixSealer.seal(prefix: prefix)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dosdevices.path), ["c:"])
    }

    func testSealReplacesLinkedUsersFolder() throws {
        let fm = FileManager.default
        let users = prefix.appendingPathComponent("drive_c/users", isDirectory: true)
        try fm.removeItem(at: users)
        try fm.createSymbolicLink(at: users, withDestinationURL: outsideHome)
        _ = try PrefixSealer.seal(prefix: prefix)
        XCTAssertTrue(SafePath.isRealDirectory(users))
        XCTAssertTrue(fm.fileExists(atPath: outsideHome.appendingPathComponent("Desktop/secret.txt").path))
    }

    func testPrefixThatIsALinkIsRefused() throws {
        let link = root.appendingPathComponent("linked-prefix")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outsideHome)
        XCTAssertThrowsError(try PrefixSealer.seal(prefix: link))
        XCTAssertFalse(PrefixSealer.audit(prefix: link).isEmpty)
    }

    func testMissingPrefixIsNoOp() throws {
        let missing = root.appendingPathComponent("nope/prefix")
        XCTAssertEqual(try PrefixSealer.seal(prefix: missing), [])
        XCTAssertEqual(PrefixSealer.audit(prefix: missing), [])
    }
}
