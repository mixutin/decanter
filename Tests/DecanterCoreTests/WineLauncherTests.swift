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

    private func makeBottle(withZDrive: Bool, isolation: IsolationLevel = .sandboxed) throws -> Bottle {
        var settings = BottleSettings()
        settings.isolation = isolation
        let bottle = Bottle(name: "B", settings: settings, url: root.appendingPathComponent("bottle", isDirectory: true))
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

    func testOutsideFileIsUsedDirectlyWhenZExistsInOpenBottle() throws {
        let bottle = try makeBottle(withZDrive: true, isolation: .open)
        let file = try makeOutsideFile()
        XCTAssertEqual(try WineLauncher.stagedProgramURL(file, in: bottle), file)
    }

    func testOutsideFileIsStagedInSealedBottleEvenWithZ() throws {
        for level in [IsolationLevel.sealed, .sandboxed] {
            let bottle = try makeBottle(withZDrive: true, isolation: level)
            let file = try makeOutsideFile()
            XCTAssertEqual(try WineLauncher.stagedProgramURL(file, in: bottle),
                           WineLauncher.stagingFolder(for: bottle).appendingPathComponent("setup.msi"))
            try FileManager.default.removeItem(at: bottle.url)
        }
    }

    func testStagingNeverWritesThroughPlantedLink() throws {
        let bottle = try makeBottle(withZDrive: false)
        let fm = FileManager.default
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        // A program in the bottle replaced the staging folder with a link to a Mac folder.
        let staging = WineLauncher.stagingFolder(for: bottle)
        try fm.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: staging, withDestinationURL: outside)

        let file = try makeOutsideFile()
        let staged = try WineLauncher.stagedProgramURL(file, in: bottle)
        XCTAssertTrue(SafePath.isInside(staged, root: bottle.prefixURL))
        XCTAssertFalse(SafePath.isSymlink(staging))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), [])

        // A link planted at the file name itself is replaced, not followed.
        let victim = outside.appendingPathComponent("victim")
        try Data("mine".utf8).write(to: victim)
        try fm.removeItem(at: staged)
        try fm.createSymbolicLink(at: staged, withDestinationURL: victim)
        _ = try WineLauncher.stagedProgramURL(file, in: bottle)
        XCTAssertEqual(try Data(contentsOf: victim), Data("mine".utf8))
        XCTAssertEqual(try Data(contentsOf: staged), Data("installer".utf8))
    }

    private func makeLauncher() -> WineLauncher {
        WineLauncher(store: BottleStore(paths: DecanterPaths(root: root.appendingPathComponent("data"))),
                     homeDirectory: root.appendingPathComponent("home"))
    }

    private let sampleSpec = ProcessSpec(
        executable: URL(fileURLWithPath: "/opt/wine/bin/wine"),
        arguments: ["C:\\app.exe", "--flag"],
        environment: ["WINEPREFIX": "/b/prefix", "DYLD_FALLBACK_LIBRARY_PATH": "/opt/wine/lib", "PATH": "/usr/bin"],
        currentDirectory: URL(fileURLWithPath: "/b/prefix/drive_c"))

    func testIsolatedSpecUnchangedWithoutSandbox() throws {
        let launcher = makeLauncher()
        let runtime = WineRuntime(id: "custom:x", name: "X", kind: .custom, root: URL(fileURLWithPath: "/opt/wine"))
        for level in [IsolationLevel.sealed, .open] {
            let bottle = try makeBottle(withZDrive: false, isolation: level)
            XCTAssertEqual(try launcher.isolatedSpec(sampleSpec, bottle: bottle, runtime: runtime), sampleSpec)
            try FileManager.default.removeItem(at: bottle.url)
        }
        #if !os(macOS)
        let sandboxed = try makeBottle(withZDrive: false, isolation: .sandboxed)
        XCTAssertEqual(try launcher.isolatedSpec(sampleSpec, bottle: sandboxed, runtime: runtime), sampleSpec)
        #endif
    }

    func testSandboxedSpecShape() {
        let spec = WineLauncher.sandboxed(sampleSpec, profilePath: "/data/Sandbox/x.sb")
        XCTAssertEqual(spec.executable.path, "/usr/bin/sandbox-exec")
        XCTAssertEqual(spec.arguments, ["-f", "/data/Sandbox/x.sb", "/usr/bin/env",
                                        "DYLD_FALLBACK_LIBRARY_PATH=/opt/wine/lib",
                                        "/opt/wine/bin/wine", "C:\\app.exe", "--flag"])
        XCTAssertEqual(spec.environment, sampleSpec.environment)
        XCTAssertEqual(spec.currentDirectory, sampleSpec.currentDirectory)

        var plain = sampleSpec
        plain.environment = ["WINEPREFIX": "/b/prefix"]
        XCTAssertEqual(WineLauncher.sandboxed(plain, profilePath: "/p.sb").arguments,
                       ["-f", "/p.sb", "/opt/wine/bin/wine", "C:\\app.exe", "--flag"])
    }

    func testSandboxProfileLivesOutsideTheBottle() throws {
        let launcher = makeLauncher()
        let bottle = try makeBottle(withZDrive: false)
        let url = launcher.sandboxProfileURL(for: bottle)
        XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Sandbox")
        XCTAssertEqual(url.lastPathComponent, bottle.id.uuidString.lowercased() + ".sb")
        XCTAssertFalse(SafePath.isInside(url, root: bottle.url))
    }

    func testSealIfNeeded() throws {
        let launcher = makeLauncher()
        let open = try makeBottle(withZDrive: true, isolation: .open)
        XCTAssertEqual(try launcher.sealIfNeeded(open), [])
        XCTAssertTrue(SafePath.isSymlink(open.prefixURL.appendingPathComponent("dosdevices/z:")))
        try FileManager.default.removeItem(at: open.url)

        let sealed = try makeBottle(withZDrive: true, isolation: .sealed)
        XCTAssertFalse(try launcher.sealIfNeeded(sealed).isEmpty)
        XCTAssertFalse(SafePath.itemExists(sealed.prefixURL.appendingPathComponent("dosdevices/z:")))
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
