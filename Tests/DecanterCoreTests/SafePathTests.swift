import XCTest
@testable import DecanterCore

final class SafePathTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-safepath-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func mkdir(_ relative: String) throws -> URL {
        let url = root.appendingPathComponent(relative, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testResolvedFollowsLinksAndKeepsMissingTail() throws {
        let real = try mkdir("real")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let resolvedReal = SafePath.resolved(real)
        XCTAssertEqual(SafePath.resolved(link), resolvedReal)
        XCTAssertEqual(SafePath.resolved(link.appendingPathComponent("a/b")).path, resolvedReal.path + "/a/b")
        XCTAssertEqual(SafePath.resolved(real.appendingPathComponent("x/../y")).path, resolvedReal.path + "/y")
        // A dangling link resolves to where it points.
        let dangling = root.appendingPathComponent("dangling")
        try FileManager.default.createSymbolicLink(atPath: dangling.path, withDestinationPath: "/nonexistent-decanter/x")
        XCTAssertEqual(SafePath.resolved(dangling).path, "/nonexistent-decanter/x")
        #if os(macOS)
        XCTAssertEqual(SafePath.resolved(URL(fileURLWithPath: "/tmp")).path, "/private/tmp")
        #endif
    }

    func testIsInsideComparesComponents() throws {
        let a = try mkdir("a/b")
        let abc = try mkdir("a/bc")
        XCTAssertTrue(SafePath.isInside(a, root: a))
        XCTAssertTrue(SafePath.isInside(a.appendingPathComponent("x/y"), root: a))
        XCTAssertFalse(SafePath.isInside(abc, root: a))
        XCTAssertFalse(SafePath.isInside(a.appendingPathComponent("../bc"), root: a))

        let outside = try mkdir("outside")
        let link = a.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertFalse(SafePath.isInside(link, root: a))
        XCTAssertFalse(SafePath.isInside(link.appendingPathComponent("file"), root: a))
    }

    func testEnsureRealDirectoryReplacesPlantedLink() throws {
        let bottle = try mkdir("bottle")
        let outside = try mkdir("outside")
        try Data("keep".utf8).write(to: outside.appendingPathComponent("precious.txt"))
        let downloads = try mkdir("bottle/prefix/drive_c/users/Public/Downloads")
        let planted = downloads.appendingPathComponent("Decanter")
        try FileManager.default.createSymbolicLink(at: planted, withDestinationURL: outside)

        try SafePath.ensureRealDirectory(planted, inside: bottle)
        XCTAssertFalse(SafePath.isSymlink(planted))
        XCTAssertTrue(SafePath.isRealDirectory(planted))
        XCTAssertTrue(SafePath.isInside(planted, root: bottle))
        // The link's target is untouched.
        XCTAssertEqual(try Data(contentsOf: outside.appendingPathComponent("precious.txt")), Data("keep".utf8))
    }

    func testEnsureRealDirectoryReplacesLinkHigherUp() throws {
        let bottle = try mkdir("bottle")
        let outside = try mkdir("outside")
        try mkdir("bottle/prefix")
        // drive_c itself swapped for a link to the outside.
        try FileManager.default.createSymbolicLink(
            at: bottle.appendingPathComponent("prefix/drive_c"), withDestinationURL: outside)
        let target = bottle.appendingPathComponent("prefix/drive_c/users/Public", isDirectory: true)
        try SafePath.ensureRealDirectory(target, inside: bottle)
        XCTAssertTrue(SafePath.isInside(target, root: bottle))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("users").path))
    }

    func testEnsureRealDirectoryRefuses() throws {
        let bottle = try mkdir("bottle")
        XCTAssertThrowsError(try SafePath.ensureRealDirectory(root.appendingPathComponent("elsewhere"), inside: bottle))
        XCTAssertThrowsError(try SafePath.ensureRealDirectory(bottle.appendingPathComponent("../x"), inside: bottle))
        try Data().write(to: bottle.appendingPathComponent("file"))
        XCTAssertThrowsError(try SafePath.ensureRealDirectory(bottle.appendingPathComponent("file/sub"), inside: bottle))

        let linkRoot = root.appendingPathComponent("linkroot")
        try FileManager.default.createSymbolicLink(at: linkRoot, withDestinationURL: bottle)
        XCTAssertThrowsError(try SafePath.ensureRealDirectory(linkRoot.appendingPathComponent("x"), inside: linkRoot))
    }

    func testReplaceItemNeverFollowsDestinationLink() throws {
        let bottle = try mkdir("bottle")
        let outside = try mkdir("outside")
        let victim = outside.appendingPathComponent("victim.txt")
        try Data("original".utf8).write(to: victim)
        let source = root.appendingPathComponent("setup.exe")
        try Data("installer".utf8).write(to: source)

        let folder = try mkdir("bottle/prefix/drive_c/staging")
        let destination = folder.appendingPathComponent("setup.exe")
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: victim)

        try SafePath.replaceItem(at: destination, withCopyOf: source, inside: bottle)
        XCTAssertFalse(SafePath.isSymlink(destination))
        XCTAssertEqual(try Data(contentsOf: destination), Data("installer".utf8))
        XCTAssertEqual(try Data(contentsOf: victim), Data("original".utf8))
        // No temporary files left behind.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["setup.exe"])
    }

    func testRemoveIfSymlinkAndRemoveItem() throws {
        let bottle = try mkdir("bottle")
        let outside = try mkdir("outside")
        try Data("x".utf8).write(to: outside.appendingPathComponent("f"))
        let link = bottle.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        SafePath.removeIfSymlink(link)
        XCTAssertFalse(SafePath.itemExists(link))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appendingPathComponent("f").path))

        // removeItem refuses a path whose folder escaped through a link.
        let escape = bottle.appendingPathComponent("escape")
        try FileManager.default.createSymbolicLink(at: escape, withDestinationURL: outside)
        SafePath.removeItem(escape.appendingPathComponent("f"), inside: bottle)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appendingPathComponent("f").path))
        // …and removes a link as a link.
        SafePath.removeItem(escape, inside: bottle)
        XCTAssertFalse(SafePath.itemExists(escape))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appendingPathComponent("f").path))
    }
}
