import XCTest
@testable import DecanterCore

final class BottleStoreTests: XCTestCase {
    private var root: URL!
    private var store: BottleStore!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-bottlestore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        store = BottleStore(paths: DecanterPaths(root: root))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testListEmptyWhenNoBottlesRoot() throws {
        XCTAssertEqual(try store.list().count, 0)
    }

    func testCreateWritesBottleJSON() throws {
        let bottle = try store.create(name: "Steam", runtimeID: "managed:wine-stable-10.0",
                                      settings: BottleSettings(windowsVersion: .win7))
        XCTAssertTrue(FileManager.default.fileExists(atPath: bottle.configURL.path))
        XCTAssertEqual(bottle.url.lastPathComponent, "Steam")

        let text = try String(contentsOf: bottle.configURL, encoding: .utf8)
        XCTAssertTrue(text.contains("\"name\""))
        XCTAssertTrue(text.contains("\"Steam\""))
        XCTAssertTrue(text.contains("\n"), "pretty-printed")
        XCTAssertFalse(text.contains("\"url\""))

        let loaded = try store.bottle(named: "Steam")
        XCTAssertEqual(loaded.id, bottle.id)
        XCTAssertEqual(loaded.runtimeID, "managed:wine-stable-10.0")
        XCTAssertEqual(loaded.settings.windowsVersion, .win7)
        XCTAssertEqual(loaded.url.lastPathComponent, bottle.url.lastPathComponent)
        XCTAssertEqual(loaded.created.timeIntervalSince1970, bottle.created.timeIntervalSince1970, accuracy: 1.0)
    }

    func testListSortedCaseInsensitively() throws {
        _ = try store.create(name: "zeta")
        _ = try store.create(name: "Alpha")
        _ = try store.create(name: "beta")
        XCTAssertEqual(try store.list().map { $0.name }, ["Alpha", "beta", "zeta"])
    }

    func testListSkipsDirectoriesWithoutConfig() throws {
        _ = try store.create(name: "Real")
        try FileManager.default.createDirectory(
            at: store.paths.bottlesRoot.appendingPathComponent("junk", isDirectory: true),
            withIntermediateDirectories: true)
        XCTAssertEqual(try store.list().map { $0.name }, ["Real"])
    }

    func testLookupByIDAndName() throws {
        let bottle = try store.create(name: "Games")
        XCTAssertEqual(try store.bottle(named: bottle.id.uuidString).id, bottle.id)
        XCTAssertEqual(try store.bottle(named: "gAmEs").id, bottle.id)
        XCTAssertThrowsError(try store.bottle(named: "nope")) { error in
            XCTAssertEqual(error as? DecanterError, .bottleNotFound("nope"))
        }
    }

    func testDuplicateNameRejectedCaseInsensitively() throws {
        _ = try store.create(name: "Steam")
        XCTAssertThrowsError(try store.create(name: "steam")) { error in
            XCTAssertEqual(error as? DecanterError, .bottleAlreadyExists("steam"))
        }
    }

    func testInvalidNames() throws {
        XCTAssertFalse(BottleStore.isValidName(""))
        XCTAssertFalse(BottleStore.isValidName("."))
        XCTAssertFalse(BottleStore.isValidName(".."))
        XCTAssertFalse(BottleStore.isValidName("a/b"))
        XCTAssertFalse(BottleStore.isValidName("a:b"))
        XCTAssertFalse(BottleStore.isValidName(String(repeating: "x", count: 65)))
        XCTAssertTrue(BottleStore.isValidName(String(repeating: "x", count: 64)))
        XCTAssertTrue(BottleStore.isValidName("My Games (2024)"))
        XCTAssertThrowsError(try store.create(name: "a/b")) { error in
            XCTAssertEqual(error as? DecanterError, .invalidBottleName("a/b"))
        }
    }

    func testDirectoryNamesSanitizedAndUniquified() throws {
        let a = try store.create(name: "A?B")
        let b = try store.create(name: "A*B")
        let c = try store.create(name: "A-B")
        XCTAssertEqual(a.url.lastPathComponent, "A-B")
        XCTAssertEqual(b.url.lastPathComponent, "A-B 2")
        XCTAssertEqual(c.url.lastPathComponent, "A-B 3")
        XCTAssertEqual(BottleStore.directoryName(for: ".hidden"), "-hidden")
        XCTAssertEqual(try store.list().count, 3)
    }

    func testSaveRoundTrip() throws {
        var bottle = try store.create(name: "Office")
        bottle.settings.graphics = .dxvk
        bottle.settings.dllOverrides = ["dinput8": "n,b"]
        bottle.programs = [PinnedProgram(name: "Word", windowsPath: "C:\\Office\\word.exe")]
        try store.save(bottle)
        let loaded = try store.bottle(named: "Office")
        XCTAssertEqual(loaded.settings, bottle.settings)
        XCTAssertEqual(loaded.programs, bottle.programs)
    }

    func testRename() throws {
        let bottle = try store.create(name: "Old")
        _ = try store.create(name: "Taken")
        XCTAssertThrowsError(try store.rename(bottle, to: "taken"))
        XCTAssertThrowsError(try store.rename(bottle, to: ""))
        let renamed = try store.rename(bottle, to: "New")
        XCTAssertEqual(renamed.name, "New")
        XCTAssertEqual(renamed.url, bottle.url)
        XCTAssertEqual(try store.bottle(named: "new").id, bottle.id)
        // Changing only the case of its own name is allowed.
        XCTAssertEqual(try store.rename(renamed, to: "NEW").name, "NEW")
    }

    func testDuplicateCopiesFiles() throws {
        let bottle = try store.create(name: "Source")
        let drive = bottle.driveC
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: drive.appendingPathComponent("file.txt"))

        let copy = try store.duplicate(bottle, as: "Copy")
        XCTAssertNotEqual(copy.id, bottle.id)
        XCTAssertEqual(copy.name, "Copy")
        XCTAssertNotEqual(copy.url.path, bottle.url.path)
        let copied = try Data(contentsOf: copy.driveC.appendingPathComponent("file.txt"))
        XCTAssertEqual(String(decoding: copied, as: UTF8.self), "hello")
        XCTAssertEqual(try store.list().map { $0.name }, ["Copy", "Source"])
        XCTAssertThrowsError(try store.duplicate(bottle, as: "source"))
    }

    func testDelete() throws {
        let bottle = try store.create(name: "Gone")
        try store.delete(bottle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bottle.url.path))
        XCTAssertEqual(try store.list().count, 0)
        XCTAssertThrowsError(try store.delete(bottle))
    }

    func testIsolationDefaultsAndRoundTrip() throws {
        let bottle = try store.create(name: "Safe")
        XCTAssertEqual(bottle.settings.isolation, .sandboxed)
        XCTAssertTrue(bottle.settings.networkAccess)
        XCTAssertEqual(bottle.settings.sharedFolders, [])

        var changed = bottle
        changed.settings.isolation = .sealed
        changed.settings.networkAccess = false
        changed.settings.sharedFolders = ["/Users/alice/Games"]
        try store.save(changed)
        // bottle.json stays in the bottle folder, outside the prefix (the sandbox's writable area).
        XCTAssertEqual(changed.configURL.deletingLastPathComponent(), bottle.url)
        XCTAssertFalse(SafePath.isInside(changed.configURL, root: changed.prefixURL))
        let loaded = try store.bottle(named: "Safe")
        XCTAssertEqual(loaded.settings.isolation, .sealed)
        XCTAssertFalse(loaded.settings.networkAccess)
        XCTAssertEqual(loaded.settings.sharedFolders, ["/Users/alice/Games"])
    }

    func testOldBottleJSONDecodesAsSandboxed() throws {
        let json = #"{"id": "6F9619FF-8B86-D011-B42D-00C04FC964FF", "name": "Old", "settings": {"windowsVersion": "win7"}}"#
        let bottle = try BottleStore.makeDecoder().decode(Bottle.self, from: Data(json.utf8))
        XCTAssertEqual(bottle.settings.isolation, .sandboxed)
        XCTAssertTrue(bottle.settings.networkAccess)
        XCTAssertEqual(bottle.settings.sharedFolders, [])

        let unknown = #"{"isolation": "something-new"}"#
        let settings = try JSONDecoder().decode(BottleSettings.self, from: Data(unknown.utf8))
        XCTAssertEqual(settings.isolation, .sandboxed)
    }

    func testIsolationLevelTexts() {
        for level in IsolationLevel.allCases {
            XCTAssertFalse(level.displayName.isEmpty)
            XCTAssertFalse(level.summary.isEmpty)
        }
        XCTAssertEqual(IsolationLevel(rawValue: "sandboxed"), .sandboxed)
    }
}
