import XCTest
@testable import DecanterCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Host-side hardening: Decanter (unsandboxed) must not be tricked by what a program in a bottle
/// leaves in its prefix (links, FIFOs, swapped folders, hostile shortcuts, terminal escapes).
final class HardeningTests: XCTestCase {
    private var root: URL!
    private var outside: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-hardening-\(UUID().uuidString)", isDirectory: true)
        outside = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("private key".utf8).write(to: outside.appendingPathComponent("id_ed25519"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeBottle(_ isolation: IsolationLevel = .sandboxed, name: String = "B") throws -> Bottle {
        var settings = BottleSettings()
        settings.isolation = isolation
        let bottle = Bottle(name: name, settings: settings,
                            url: root.appendingPathComponent("Bottles/\(name)", isDirectory: true))
        try FileManager.default.createDirectory(at: bottle.driveC.appendingPathComponent("users/Public"),
                                                withIntermediateDirectories: true)
        let dosdevices = bottle.prefixURL.appendingPathComponent("dosdevices", isDirectory: true)
        try FileManager.default.createDirectory(at: dosdevices, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: dosdevices.appendingPathComponent("c:").path,
                                                   withDestinationPath: "../drive_c")
        return bottle
    }

    // MARK: - SafePath

    func testReadRegularFileRefusesFIFOAndLinks() throws {
        let fifo = root.appendingPathComponent("pipe.lnk")
        XCTAssertEqual(mkfifo(fifo.path, 0o644), 0)
        // Must return (not block on a FIFO without a writer) and refuse it.
        XCTAssertThrowsError(try SafePath.readRegularFile(fifo, maxBytes: 100))
        XCTAssertThrowsError(try ShellLink(url: fifo))

        let link = root.appendingPathComponent("link.lnk")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.appendingPathComponent("id_ed25519"))
        XCTAssertThrowsError(try SafePath.readRegularFile(link, maxBytes: 100))
        XCTAssertEqual(try SafePath.readRegularFile(link, maxBytes: 7, followLinks: true), Data("private".utf8))
    }

    func testReplaceItemRefusesLinkOrFIFOSource() throws {
        let bottleRoot = root.appendingPathComponent("bottle", isDirectory: true)
        let destination = bottleRoot.appendingPathComponent("prefix/drive_c/x.exe")
        let link = root.appendingPathComponent("x.exe")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside.appendingPathComponent("id_ed25519"))
        XCTAssertThrowsError(try SafePath.replaceItem(at: destination, withCopyOf: link, inside: bottleRoot))
        let fifo = root.appendingPathComponent("fifo.exe")
        XCTAssertEqual(mkfifo(fifo.path, 0o644), 0)
        XCTAssertThrowsError(try SafePath.replaceItem(at: destination, withCopyOf: fifo, inside: bottleRoot))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testRemoveItemDoesNotFollowLinksInside() throws {
        let bottleRoot = root.appendingPathComponent("bottle", isDirectory: true)
        let folder = bottleRoot.appendingPathComponent("prefix/drive_c/staging", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("escape"), withDestinationURL: outside)
        SafePath.removeItem(folder, inside: bottleRoot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outside.appendingPathComponent("id_ed25519").path))
    }

    func testCopyTreeCopiesLinksAsLinksAndSkipsFIFOs() throws {
        let source = root.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: source.appendingPathComponent("sub/a.txt"))
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("home"), withDestinationURL: outside)
        XCTAssertEqual(mkfifo(source.appendingPathComponent("fifo").path, 0o644), 0)
        let destination = root.appendingPathComponent("dst", isDirectory: true)
        try SafePath.copyTree(from: source, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("sub/a.txt")), Data("a".utf8))
        XCTAssertTrue(SafePath.isSymlink(destination.appendingPathComponent("home")))
        XCTAssertFalse(SafePath.itemExists(destination.appendingPathComponent("fifo")))
        // The linked folder was not copied (no private key ended up in the copy as a file).
        XCTAssertFalse(SafePath.isRealDirectory(destination.appendingPathComponent("home")))
    }

    // MARK: - Sealing

    func testSealReplacesDriveCLinkEvenInsideThePrefix() throws {
        let bottle = try makeBottle()
        let fm = FileManager.default
        let app = bottle.prefixURL.appendingPathComponent("x.app/Contents/MacOS", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        try fm.moveItem(at: bottle.driveC, to: bottle.prefixURL.appendingPathComponent("drive_c.bak"))
        try fm.createSymbolicLink(atPath: bottle.driveC.path, withDestinationPath: "x.app")
        XCTAssertTrue(PrefixSealer.audit(prefix: bottle.prefixURL).contains { $0.contains("drive_c is a link") })
        _ = try PrefixSealer.seal(prefix: bottle.prefixURL)
        XCTAssertTrue(SafePath.isRealDirectory(bottle.driveC))
        XCTAssertTrue(fm.fileExists(atPath: app.path), "the link's target is untouched")
    }

    func testSealerNotesAreSanitized() throws {
        let bottle = try makeBottle()
        let dosdevices = bottle.prefixURL.appendingPathComponent("dosdevices")
        try FileManager.default.createSymbolicLink(atPath: dosdevices.appendingPathComponent("z:").path,
                                                   withDestinationPath: "/\u{1B}]52;c;AAAA\u{07}")
        let problems = PrefixSealer.audit(prefix: bottle.prefixURL)
        XCTAssertFalse(problems.isEmpty)
        XCTAssertFalse(problems.joined().contains("\u{1B}"))
    }

    // MARK: - Staging

    func testStagingRefusesPathsFromTheBottleOutsideDriveC() throws {
        let bottle = try makeBottle()
        // A planted link elsewhere in the prefix to a private file.
        let evil = bottle.prefixURL.appendingPathComponent("evil", isDirectory: true)
        try FileManager.default.createDirectory(at: evil, withIntermediateDirectories: true)
        let planted = evil.appendingPathComponent("Game.exe")
        try FileManager.default.createSymbolicLink(at: planted, withDestinationURL: outside.appendingPathComponent("id_ed25519"))
        // As if it came from a Start Menu shortcut / Windows path: refused.
        XCTAssertThrowsError(try WineLauncher.stagedProgramURL(planted, in: bottle, chosenByUser: false))
        // Even as a Mac path, a file that resolves into the bottle outside drive C: is not copied.
        let inBottle = evil.appendingPathComponent("real.exe")
        try Data("MZ".utf8).write(to: inBottle)
        XCTAssertThrowsError(try WineLauncher.stagedProgramURL(inBottle, in: bottle, chosenByUser: true))
        // A link to a private file is never copied either.
        XCTAssertThrowsError(try WineLauncher.stagedProgramURL(planted, in: bottle, chosenByUser: true))
        let staging = WineLauncher.stagingFolder(for: bottle)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.appendingPathComponent("Game.exe").path))

        // A drive_c path that leads out through a link is refused when it came from the bottle.
        let escape = bottle.driveC.appendingPathComponent("escape.exe")
        try FileManager.default.createSymbolicLink(at: escape, withDestinationURL: outside.appendingPathComponent("id_ed25519"))
        XCTAssertThrowsError(try WineLauncher.stagedProgramURL(escape, in: bottle, chosenByUser: false))

        // A file the user picked outside the bottle is copied.
        let setup = root.appendingPathComponent("setup.exe")
        try Data("MZ setup".utf8).write(to: setup)
        let staged = try WineLauncher.stagedProgramURL(setup, in: bottle, chosenByUser: true)
        XCTAssertEqual(try Data(contentsOf: staged), Data("MZ setup".utf8))
    }

    func testDiscoveredProgramsMustBeOnDriveC() throws {
        let bottle = try makeBottle()
        let fm = FileManager.default
        let programs = bottle.driveC.appendingPathComponent("ProgramData/Microsoft/Windows/Start Menu/Programs",
                                                             isDirectory: true)
        try fm.createDirectory(at: programs, withIntermediateDirectories: true)
        // A relative target that climbs out of drive_c, to a link to a private file.
        let evil = bottle.prefixURL.appendingPathComponent("evil", isDirectory: true)
        try fm.createDirectory(at: evil, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: evil.appendingPathComponent("Game.exe"),
                                  withDestinationURL: outside.appendingPathComponent("id_ed25519"))
        // Programs → Start Menu → Windows → Microsoft → ProgramData → drive_c → prefix.
        try ShellLinkFixture.make(relativePath: "..\\..\\..\\..\\..\\..\\evil\\Game.exe")
            .write(to: programs.appendingPathComponent("Game.lnk"))
        // A FIFO named like a shortcut must not hang the scan.
        XCTAssertEqual(mkfifo(programs.appendingPathComponent("Hang.lnk").path, 0o644), 0)
        // A legitimate program still shows up.
        let app = bottle.driveC.appendingPathComponent("Program Files/Vendor/app.exe")
        try fm.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PEFixture.make(machine: 0x8664, magic: 0x20b, subsystem: 2).write(to: app)

        let scanner = ProgramScanner()
        let link = programs.appendingPathComponent("Game.lnk")
        let target = try XCTUnwrap(try ShellLink(url: link).targetPath)
        let resolved = try XCTUnwrap(scanner.resolveTarget(target, linkURL: link,
                                                           mapper: PathMapper(prefix: bottle.prefixURL)))
        XCTAssertEqual(SafePath.resolved(resolved.hostURL), SafePath.resolved(evil.appendingPathComponent("Game.exe")),
                       "the shortcut really points at the planted link")
        let found = scanner.scan(bottle: bottle)
        XCTAssertEqual(found.map { $0.name }, ["app"])
    }

    // MARK: - Environment

    func testSecretsAreNotPassedToIsolatedBottles() throws {
        let parent = ["PATH": "/usr/bin", "HOME": "/Users/x", "LANG": "en_US.UTF-8", "LC_ALL": "C",
                      "SSH_AUTH_SOCK": "/private/tmp/com.apple.launchd.x/Listeners",
                      "GITHUB_TOKEN": "ghp_secret", "AWS_SECRET_ACCESS_KEY": "aws", "WINEDEBUG": "+all",
                      "DYLD_INSERT_LIBRARIES": "/tmp/evil.dylib"]
        let filtered = WineEnvironment.filteredBase(parent)
        XCTAssertEqual(Set(filtered.keys), ["PATH", "HOME", "LANG", "LC_ALL", "WINEDEBUG"])
        let sandboxed = try makeBottle()
        XCTAssertNil(WineEnvironment.baseEnvironment(for: sandboxed, from: parent)["GITHUB_TOKEN"])
        let env = WineEnvironment.make(bottle: sandboxed,
                                       runtime: WineRuntime(id: "custom:x", name: "X", kind: .custom,
                                                            root: root.appendingPathComponent("rt")),
                                       base: WineEnvironment.baseEnvironment(for: sandboxed, from: parent))
        XCTAssertNil(env["SSH_AUTH_SOCK"])
        XCTAssertNil(env["AWS_SECRET_ACCESS_KEY"])
        let open = try makeBottle(.open, name: "Open")
        XCTAssertEqual(WineEnvironment.baseEnvironment(for: open, from: parent)["GITHUB_TOKEN"], "ghp_secret")
    }

    // MARK: - Shared folders

    func testSharedFolderPolicy() {
        let home = URL(fileURLWithPath: "/Users/alice", isDirectory: true)
        let data = URL(fileURLWithPath: "/Users/alice/Library/Application Support/Decanter", isDirectory: true)
        func verdict(_ path: String) -> SharedFolderPolicy.Verdict {
            SharedFolderPolicy.verdict(for: path, home: home, dataRoot: data)
        }
        for refused in ["/", "/Users", "/Users/alice", "/Users/alice/Library/Application Support",
                        "/Users/alice/Library/Application Support/Decanter/Bottles", "relative"] {
            guard case .refused = verdict(refused) else { return XCTFail("\(refused) should be refused") }
        }
        for risky in ["/Users/alice/Library/Mail", "/Users/alice/.ssh", "/Users/alice/.gnupg/x"] {
            guard case .needsConfirmation = verdict(risky) else { return XCTFail("\(risky) needs confirmation") }
        }
        XCTAssertEqual(verdict("/Users/alice/Games"), .allowed)
        XCTAssertEqual(verdict("/Applications/Some Game"), .allowed)
    }

    // MARK: - Output limits and sanitizing

    func testOutputCollectorKeepsOnlyTheTail() {
        let collector = ProcessOutputCollector(log: nil)
        let chunk = Data(repeating: UInt8(ascii: "a"), count: 1 << 16)
        for _ in 0..<40 { collector.append(chunk) }
        collector.append(Data("END".utf8))
        let output = collector.finish()
        XCTAssertEqual(output.utf8.count, ProcessRunner.maximumCapturedOutput)
        XCTAssertTrue(output.hasSuffix("END"))
    }

    func testTextSanitizer() {
        XCTAssertEqual(TextSanitizer.visible("a\u{1B}[31mb\u{07}"), "a\\u{1B}[31mb\\u{7}")
        XCTAssertEqual(TextSanitizer.visible("x\ny\tz", keepNewlines: true), "x\ny\tz")
        XCTAssertEqual(TextSanitizer.visible("x\ny"), "x\\u{A}y")
        XCTAssertEqual(TextSanitizer.visible("caf\u{E9} \u{9B}"), "caf\u{E9} \\u{9B}")
    }

    // MARK: - Shortcuts

    func testRemoveShortcutsForBottle() throws {
        let directory = root.appendingPathComponent("Applications", isDirectory: true)
        let bottleID = UUID()
        let other = UUID()
        for (name, id) in [("Mine", bottleID), ("Other", other)] {
            let contents = directory.appendingPathComponent("\(name).app/Contents", isDirectory: true)
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let plist = ShortcutBuilder.infoPlist(name: name,
                                                  identifierSuffix: id.uuidString.lowercased() + "." + UUID().uuidString.lowercased())
            try Data(plist.utf8).write(to: contents.appendingPathComponent("Info.plist"))
        }
        XCTAssertEqual(ShortcutBuilder.shortcuts(forBottleID: bottleID, in: directory).map { $0.lastPathComponent }, ["Mine.app"])
        XCTAssertEqual(ShortcutBuilder.removeShortcuts(forBottleID: bottleID, in: directory).count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Mine.app").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("Other.app").path))
    }
}
