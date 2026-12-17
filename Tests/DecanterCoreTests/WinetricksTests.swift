import XCTest
@testable import DecanterCore

final class WinetricksTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-winetricks-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    func testPinnedScriptConstants() {
        XCTAssertEqual(Winetricks.scriptVersion, "20260125")
        XCTAssertEqual(Winetricks.scriptDownloadURL.absoluteString,
                       "https://raw.githubusercontent.com/Winetricks/winetricks/20260125/src/winetricks")
        XCTAssertEqual(Winetricks.scriptSHA256,
                       "431f82fc74000e6c864409f1d8fb495d696c03928808e3e8acffc45179312a7b")
        XCTAssertEqual(Winetricks.scriptSHA256.count, 64)
        XCTAssertFalse(Winetricks.scriptDownloadURL.absoluteString.contains("/master/"))
        XCTAssertTrue(Downloader.isAllowed(Winetricks.scriptDownloadURL))
    }

    func testManagedScriptLocation() {
        let paths = DecanterPaths(root: tempRoot)
        let winetricks = Winetricks(paths: paths, launcher: WineLauncher(store: BottleStore(paths: paths)))
        XCTAssertEqual(winetricks.managedScriptURL.lastPathComponent, "winetricks-20260125")
        XCTAssertEqual(winetricks.managedScriptURL.deletingLastPathComponent().standardizedFileURL,
                       paths.toolsRoot.standardizedFileURL)
    }

    func testOnlyVerifiedManagedScriptIsUsed() throws {
        let script = tempRoot.appendingPathComponent("winetricks-20260125")
        try Data("#!/bin/sh\n# winetricks (tampered)\n".utf8).write(to: script)
        XCTAssertFalse(Winetricks.isVerifiedScript(at: script))
        XCTAssertFalse(Winetricks.isVerifiedScript(at: tempRoot.appendingPathComponent("missing")))
    }

    func testSpecUsesCacheInsidePrefix() {
        let root = URL(fileURLWithPath: "/tmp/decanter-wt-\(UUID().uuidString)", isDirectory: true)
        let bottle = Bottle(name: "B", url: root)
        let runtime = WineRuntime(id: "custom:/rt", name: "RT", kind: .custom,
                                  root: URL(fileURLWithPath: "/rt", isDirectory: true))
        let spec = Winetricks.spec(script: URL(fileURLWithPath: "/tools/winetricks"),
                                   verbs: ["corefonts"], bottle: bottle, runtime: runtime,
                                   base: ["PATH": "/usr/bin", "HOME": "/Users/someone"])
        let cache = bottle.prefixURL.appendingPathComponent(".decanter-cache", isDirectory: true).path
        XCTAssertEqual(spec.environment["W_CACHE"], cache)
        XCTAssertEqual(spec.environment["XDG_CACHE_HOME"], cache)
        XCTAssertEqual(Winetricks.cacheDirectory(for: bottle).path, cache)
        XCTAssertEqual(spec.environment["WINETRICKS_LATEST_VERSION_CHECK"], "disabled")
        XCTAssertEqual(spec.currentDirectory?.standardizedFileURL, bottle.prefixURL.standardizedFileURL)
    }

    func testScriptIsStagedInsidePrefixAndNotThroughSymlinks() throws {
        let bottle = Bottle(name: "B", url: tempRoot.appendingPathComponent("bottle", isDirectory: true))
        try FileManager.default.createDirectory(at: bottle.prefixURL, withIntermediateDirectories: true)
        // An attacker inside the prefix points the tools folder at a host folder.
        let hostFolder = tempRoot.appendingPathComponent("host", isDirectory: true)
        try FileManager.default.createDirectory(at: hostFolder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: bottle.prefixURL.appendingPathComponent(".decanter-tools").path,
            withDestinationPath: hostFolder.path)

        let source = tempRoot.appendingPathComponent("winetricks")
        try Data("#!/bin/sh\necho winetricks\n".utf8).write(to: source)
        let staged = try Winetricks.stageScript(source, in: bottle)

        XCTAssertTrue(SafePath.isInside(staged, root: bottle.prefixURL))
        XCTAssertEqual(try Data(contentsOf: staged), try Data(contentsOf: source))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: staged.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: hostFolder.path), [])
        let attributes = try FileManager.default.attributesOfItem(
            atPath: bottle.prefixURL.appendingPathComponent(".decanter-tools").path)
        XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeDirectory)
    }
}
