import XCTest
@testable import DecanterCore

final class RuntimeTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-runtime-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    // MARK: - Helpers

    private func makeFakeWineRoot(at root: URL, binary: String = "wine") throws {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let wine = bin.appendingPathComponent(binary)
        try Data("#!/bin/sh\necho wine-10.0\n".utf8).write(to: wine)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)],
                                              ofItemAtPath: wine.path)
    }

    private func makePaths() -> DecanterPaths {
        return DecanterPaths(root: tempRoot.appendingPathComponent("home", isDirectory: true))
    }

    private func resolved(_ url: URL) -> String {
        return url.standardizedFileURL.resolvingSymlinksInPath().path
    }

    private func writeInfoPlist(in app: URL, version: String) throws {
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>CFBundleShortVersionString</key>
            <string>\(version)</string>
        </dict>
        </plist>
        """
        try Data(xml.utf8).write(to: contents.appendingPathComponent("Info.plist"))
    }

    // MARK: - parseVersion

    func testParseVersion() {
        XCTAssertEqual(RuntimeDiscovery.parseVersion("wine-10.0 (Staging)"), "10.0")
        XCTAssertEqual(RuntimeDiscovery.parseVersion("wine-9.0"), "9.0")
        XCTAssertEqual(RuntimeDiscovery.parseVersion("wine-9.0\n"), "9.0")
        XCTAssertEqual(RuntimeDiscovery.parseVersion("some warning\nwine-8.21 (Staging)\n"), "8.21")
        XCTAssertNil(RuntimeDiscovery.parseVersion(""))
        XCTAssertNil(RuntimeDiscovery.parseVersion("command not found"))
    }

    // MARK: - RuntimeCatalog

    private let releasesFixture = """
    [
      {
        "tag_name": "10.2",
        "name": "Wine 10.2",
        "draft": false,
        "prerelease": false,
        "assets": [
          {
            "name": "wine-devel-10.2-osx64.tar.xz",
            "size": 210000000,
            "browser_download_url": "https://github.com/Gcenx/macOS_Wine_builds/releases/download/10.2/wine-devel-10.2-osx64.tar.xz",
            "digest": "sha256:ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
          },
          {
            "name": "wine-staging-10.2-osx64.tar.xz",
            "size": 220000000,
            "browser_download_url": "https://github.com/Gcenx/macOS_Wine_builds/releases/download/10.2/wine-staging-10.2-osx64.tar.xz",
            "digest": null
          },
          {
            "name": "wine-devel-10.2-osx64.tar.xz.sig",
            "size": 500,
            "browser_download_url": "https://example.invalid/sig"
          },
          {
            "name": "wine-devel-10.2-osx.tar.xz",
            "size": 500,
            "browser_download_url": "https://example.invalid/other"
          }
        ]
      },
      {
        "tag_name": "draft",
        "draft": true,
        "assets": [
          {
            "name": "wine-stable-99.0-osx64.tar.xz",
            "size": 1,
            "browser_download_url": "https://example.invalid/draft"
          }
        ]
      },
      {
        "tag_name": "10.0",
        "name": "Wine 10.0",
        "draft": false,
        "prerelease": false,
        "assets": [
          {
            "name": "wine-stable-10.0-osx64.tar.xz",
            "size": 200000000,
            "browser_download_url": "https://github.com/Gcenx/macOS_Wine_builds/releases/download/10.0/wine-stable-10.0-osx64.tar.xz",
            "digest": "md5:0123"
          },
          {
            "name": "wine-stable-10.0-osx64.tar.xz",
            "size": 200000000,
            "browser_download_url": "https://example.invalid/duplicate"
          }
        ]
      },
      {
        "tag_name": "crossover-wine-23.7.1",
        "draft": false,
        "assets": [
          {
            "name": "wine-crossover-23.7.1-osx64.tar.xz",
            "size": 190000000,
            "browser_download_url": "https://github.com/Gcenx/macOS_Wine_builds/releases/download/crossover-wine-23.7.1/wine-crossover-23.7.1-osx64.tar.xz"
          },
          {
            "name": "wine-staging-9.9-rc1-osx64.tar.xz",
            "size": 1,
            "browser_download_url": "https://example.invalid/rc"
          },
          {
            "name": "wine-stable-9.0-osx64.tar.xz",
            "size": 180000000,
            "browser_download_url": "https://github.com/Gcenx/macOS_Wine_builds/releases/download/9.0/wine-stable-9.0-osx64.tar.xz"
          }
        ]
      }
    ]
    """

    func testParseGitHubReleases() throws {
        let releases = try RuntimeCatalog.parseGitHubReleases(Data(releasesFixture.utf8))
        XCTAssertEqual(releases.map { $0.id }, [
            "wine-crossover-23.7.1",
            "wine-devel-10.2",
            "wine-staging-10.2",
            "wine-stable-10.0",
            "wine-stable-9.0",
        ])

        let devel = try XCTUnwrap(releases.first(where: { $0.id == "wine-devel-10.2" }))
        XCTAssertEqual(devel.channel, "devel")
        XCTAssertEqual(devel.version, "10.2")
        XCTAssertEqual(devel.name, "Wine Devel 10.2")
        XCTAssertEqual(devel.sizeBytes, 210_000_000)
        XCTAssertEqual(devel.sha256, "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789")
        XCTAssertEqual(devel.downloadURL.absoluteString,
                       "https://github.com/Gcenx/macOS_Wine_builds/releases/download/10.2/wine-devel-10.2-osx64.tar.xz")

        let staging = try XCTUnwrap(releases.first(where: { $0.id == "wine-staging-10.2" }))
        XCTAssertNil(staging.sha256)
        XCTAssertEqual(staging.name, "Wine Staging 10.2")

        let stable = try XCTUnwrap(releases.first(where: { $0.id == "wine-stable-10.0" }))
        XCTAssertNil(stable.sha256, "non-sha256 digests are ignored")
        XCTAssertEqual(stable.name, "Wine Stable 10.0")
        XCTAssertEqual(stable.downloadURL.host, "github.com", "first duplicate wins")

        let cx = try XCTUnwrap(releases.first(where: { $0.id == "wine-crossover-23.7.1" }))
        XCTAssertEqual(cx.channel, "crossover")
        XCTAssertEqual(cx.version, "23.7.1")

        XCTAssertFalse(releases.contains(where: { $0.version == "99.0" }), "drafts are skipped")
    }

    func testParseGitHubReleasesEmptyArray() throws {
        XCTAssertEqual(try RuntimeCatalog.parseGitHubReleases(Data("[]".utf8)), [])
    }

    func testParseGitHubReleasesRejectsUnexpectedJSON() {
        XCTAssertThrowsError(try RuntimeCatalog.parseGitHubReleases(Data("{\"message\": \"API rate limit exceeded\"}".utf8)))
        XCTAssertThrowsError(try RuntimeCatalog.parseGitHubReleases(Data("not json".utf8)))
    }

    func testParseAssetName() {
        XCTAssertEqual(RuntimeCatalog.parseAssetName("wine-stable-10.0-osx64.tar.xz")?.channel, "stable")
        XCTAssertEqual(RuntimeCatalog.parseAssetName("wine-stable-10.0-osx64.tar.xz")?.version, "10.0")
        XCTAssertNil(RuntimeCatalog.parseAssetName("wine-nightly-10.0-osx64.tar.xz"))
        XCTAssertNil(RuntimeCatalog.parseAssetName("wine-stable-x10.0-osx64.tar.xz"))
        XCTAssertNil(RuntimeCatalog.parseAssetName("wine-osx64.tar.xz"))
        XCTAssertNil(RuntimeCatalog.parseAssetName("wine-stable-10.0-osx64.tar.gz"))
    }

    // MARK: - findWineRoot / inspect

    func testFindWineRootNested() throws {
        let extracted = tempRoot.appendingPathComponent("extracted", isDirectory: true)
        let wineRoot = extracted
            .appendingPathComponent("Wine Stable.app/Contents/Resources/wine", isDirectory: true)
        try makeFakeWineRoot(at: wineRoot)
        // A decoy directory without a binary.
        try FileManager.default.createDirectory(
            at: extracted.appendingPathComponent("docs/bin", isDirectory: true),
            withIntermediateDirectories: true)

        let found = try XCTUnwrap(RuntimeInstaller.findWineRoot(in: extracted))
        XCTAssertEqual(resolved(found), resolved(wineRoot))
    }

    func testFindWineRootAcceptsWine64AndRoot() throws {
        let root = tempRoot.appendingPathComponent("w64", isDirectory: true)
        try makeFakeWineRoot(at: root, binary: "wine64")
        let found = try XCTUnwrap(RuntimeInstaller.findWineRoot(in: root))
        XCTAssertEqual(resolved(found), resolved(root))
    }

    func testFindWineRootReturnsNilWithoutExecutable() throws {
        let root = tempRoot.appendingPathComponent("nowine", isDirectory: true)
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        // Present but not executable.
        let wine = bin.appendingPathComponent("wine")
        try Data("x".utf8).write(to: wine)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o644)],
                                              ofItemAtPath: wine.path)
        XCTAssertNil(RuntimeInstaller.findWineRoot(in: root))
        XCTAssertNil(RuntimeInstaller.findWineRoot(in: tempRoot.appendingPathComponent("missing")))
    }

    func testInspect() throws {
        let root = tempRoot.appendingPathComponent("my-wine", isDirectory: true)
        XCTAssertNil(RuntimeDiscovery.inspect(root: root, kind: .custom))
        try makeFakeWineRoot(at: root)
        let runtime = try XCTUnwrap(RuntimeDiscovery.inspect(root: root, kind: .custom, name: "Mine"))
        XCTAssertEqual(runtime.kind, .custom)
        XCTAssertEqual(runtime.name, "Mine")
        XCTAssertNil(runtime.version)
        XCTAssertFalse(runtime.supportsD3DMetal)
        XCTAssertTrue(runtime.id.hasPrefix("custom:"))

        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("lib/external/D3DMetal.framework", isDirectory: true),
            withIntermediateDirectories: true)
        let withMetal = try XCTUnwrap(RuntimeDiscovery.inspect(root: root, kind: .custom))
        XCTAssertTrue(withMetal.supportsD3DMetal)
    }

    // MARK: - Discovery

    func testDiscoveryManagedCustomAndDefault() throws {
        let paths = makePaths()
        try paths.ensureDirectories()

        // Managed runtime as RuntimeInstaller lays it out.
        let managedDir = paths.runtimesRoot.appendingPathComponent("wine-stable-10.0", isDirectory: true)
        let managedRoot = managedDir.appendingPathComponent("Wine Stable.app/Contents/Resources/wine",
                                                            isDirectory: true)
        try makeFakeWineRoot(at: managedRoot)
        let managed = WineRuntime(id: "managed:wine-stable-10.0", name: "Wine Stable 10.0",
                                  version: "10.0", kind: .managed, root: managedRoot)
        try RuntimeInstaller.writeManifest(managed, in: managedDir)

        // A second managed runtime whose manifest points at a stale absolute root
        // (as after moving the data folder): the root must be re-found inside the directory.
        let movedDir = paths.runtimesRoot.appendingPathComponent("wine-devel-10.2", isDirectory: true)
        let movedRoot = movedDir.appendingPathComponent("wine", isDirectory: true)
        try makeFakeWineRoot(at: movedRoot)
        let stale = WineRuntime(id: "managed:wine-devel-10.2", name: "Wine Devel 10.2", version: "10.2",
                                kind: .managed, root: URL(fileURLWithPath: "/nonexistent/decanter/wine"))
        try RuntimeInstaller.writeManifest(stale, in: movedDir)

        // A directory without runtime.json is ignored.
        try makeFakeWineRoot(at: paths.runtimesRoot.appendingPathComponent("stray", isDirectory: true))

        // Custom runtime from preferences, plus one whose folder is gone.
        let customRoot = tempRoot.appendingPathComponent("custom-wine", isDirectory: true)
        try makeFakeWineRoot(at: customRoot)
        let custom = try XCTUnwrap(RuntimeDiscovery.inspect(root: customRoot, kind: .custom, name: "My Wine"))
        let gone = WineRuntime(id: "custom:gone", name: "Gone", kind: .custom,
                               root: tempRoot.appendingPathComponent("gone", isDirectory: true))
        var preferences = DecanterPreferences(defaultRuntimeID: nil, customRuntimes: [custom, gone])
        try preferences.save(to: paths)

        let discovery = RuntimeDiscovery(paths: paths, searchRoots: [])
        let all = discovery.discover()
        XCTAssertEqual(all.map { $0.id }, ["managed:wine-devel-10.2", "managed:wine-stable-10.0", custom.id])
        XCTAssertEqual(all[0].version, "10.2")
        XCTAssertEqual(resolved(all[0].root), resolved(movedRoot))
        XCTAssertEqual(all[1].kind, .managed)
        XCTAssertEqual(all[1].name, "Wine Stable 10.0")
        XCTAssertEqual(resolved(all[1].root), resolved(managedRoot))
        XCTAssertEqual(all[2].kind, .custom)

        XCTAssertEqual(discovery.runtime(id: custom.id)?.name, "My Wine")
        XCTAssertNil(discovery.runtime(id: "custom:gone"))

        XCTAssertEqual(discovery.defaultRuntime()?.id, "managed:wine-devel-10.2")
        preferences.defaultRuntimeID = custom.id
        try preferences.save(to: paths)
        XCTAssertEqual(discovery.defaultRuntime()?.id, custom.id)
        preferences.defaultRuntimeID = "managed:does-not-exist"
        try preferences.save(to: paths)
        XCTAssertEqual(discovery.defaultRuntime()?.id, "managed:wine-devel-10.2")
    }

    func testDiscoveryEmpty() {
        let discovery = RuntimeDiscovery(paths: makePaths(), searchRoots: [])
        XCTAssertEqual(discovery.discover(), [])
        XCTAssertNil(discovery.defaultRuntime())
    }

    func testDiscoveryAppBundlesInSearchRoot() throws {
        let apps = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        let devel = apps.appendingPathComponent("Wine Devel.app", isDirectory: true)
        let develRoot = devel.appendingPathComponent("Contents/Resources/wine", isDirectory: true)
        try makeFakeWineRoot(at: develRoot)
        try writeInfoPlist(in: devel, version: "10.2")
        try FileManager.default.createDirectory(
            at: develRoot.appendingPathComponent("lib/external/D3DMetal.framework", isDirectory: true),
            withIntermediateDirectories: true)

        let stable = apps.appendingPathComponent("Wine Stable.app", isDirectory: true)
        try makeFakeWineRoot(at: stable.appendingPathComponent("Contents/Resources/wine", isDirectory: true))
        try writeInfoPlist(in: stable, version: "9.0")

        // Not a Wine app.
        try FileManager.default.createDirectory(
            at: apps.appendingPathComponent("Other.app/Contents/MacOS", isDirectory: true),
            withIntermediateDirectories: true)

        // Listing the same folder twice must not duplicate runtimes.
        let discovery = RuntimeDiscovery(paths: makePaths(), searchRoots: [apps, apps, stable])
        let all = discovery.discover()
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all.map { $0.name }, ["Wine Devel", "Wine Stable"])
        XCTAssertEqual(all[0].kind, .appBundle)
        XCTAssertEqual(all[0].version, "10.2")
        XCTAssertTrue(all[0].supportsD3DMetal)
        XCTAssertEqual(all[1].version, "9.0")
        XCTAssertFalse(all[1].supportsD3DMetal)
    }

    func testDiscoveryOrdersManagedBeforeAppBundles() throws {
        let paths = makePaths()
        try paths.ensureDirectories()
        let managedDir = paths.runtimesRoot.appendingPathComponent("wine-stable-9.0", isDirectory: true)
        let managedRoot = managedDir.appendingPathComponent("wine", isDirectory: true)
        try makeFakeWineRoot(at: managedRoot)
        try RuntimeInstaller.writeManifest(
            WineRuntime(id: "managed:wine-stable-9.0", name: "Wine Stable 9.0", version: "9.0",
                        kind: .managed, root: managedRoot),
            in: managedDir)

        let apps = tempRoot.appendingPathComponent("Apps", isDirectory: true)
        let app = apps.appendingPathComponent("Wine Staging.app", isDirectory: true)
        try makeFakeWineRoot(at: app.appendingPathComponent("Contents/Resources/wine", isDirectory: true))
        try writeInfoPlist(in: app, version: "10.5")

        let all = RuntimeDiscovery(paths: paths, searchRoots: [apps]).discover()
        XCTAssertEqual(all.map { $0.kind }, [.managed, .appBundle])
    }

    func testCompareVersions() {
        XCTAssertEqual(RuntimeDiscovery.compareVersions("10.0", "9.22"), 1)
        XCTAssertEqual(RuntimeDiscovery.compareVersions("9.0", "9.0.0"), 0)
        XCTAssertEqual(RuntimeDiscovery.compareVersions("8.21", "8.3"), 1)
        XCTAssertEqual(RuntimeDiscovery.compareVersions(nil, "1.0"), -1)
        XCTAssertEqual(RuntimeDiscovery.compareVersions("1.0", nil), 1)
    }

    // MARK: - Uninstall

    func testUninstallManagedRemovesDirectory() throws {
        let paths = makePaths()
        try paths.ensureDirectories()
        let dir = paths.runtimesRoot.appendingPathComponent("wine-stable-10.0", isDirectory: true)
        let root = dir.appendingPathComponent("Wine Stable.app/Contents/Resources/wine", isDirectory: true)
        try makeFakeWineRoot(at: root)
        let runtime = WineRuntime(id: "managed:wine-stable-10.0", name: "Wine Stable 10.0",
                                  version: "10.0", kind: .managed, root: root)
        try RuntimeInstaller.writeManifest(runtime, in: dir)

        let installer = RuntimeInstaller(paths: paths)
        try installer.uninstall(runtime)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.runtimesRoot.path))
        XCTAssertThrowsError(try installer.uninstall(runtime))
    }

    func testUninstallNonManagedThrowsUnsupported() throws {
        let root = tempRoot.appendingPathComponent("brew", isDirectory: true)
        try makeFakeWineRoot(at: root)
        let runtime = try XCTUnwrap(RuntimeDiscovery.inspect(root: root, kind: .homebrew))
        let installer = RuntimeInstaller(paths: makePaths())
        XCTAssertThrowsError(try installer.uninstall(runtime)) { error in
            guard let decanterError = error as? DecanterError, case .unsupported = decanterError else {
                return XCTFail("expected .unsupported, got \(error)")
            }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
    }

    // MARK: - Downloader (offline, file:// URLs)

    func testDownloaderCopiesFileURLAndVerifiesChecksum() async throws {
        let source = tempRoot.appendingPathComponent("source.txt")
        try Data("abc".utf8).write(to: source)
        let destination = tempRoot.appendingPathComponent("out/nested/abc.txt")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("old contents".utf8).write(to: destination)

        let downloader = Downloader()
        try await downloader.download(
            from: source, to: destination,
            expectedSHA256: "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD")
        XCTAssertEqual(try Data(contentsOf: destination), Data("abc".utf8))

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, ["abc.txt"])
    }

    func testDownloaderChecksumMismatchThrows() async throws {
        let source = tempRoot.appendingPathComponent("source.txt")
        try Data("abc".utf8).write(to: source)
        let destination = tempRoot.appendingPathComponent("mismatch/abc.txt")
        let wrong = String(repeating: "0", count: 64)
        do {
            try await Downloader().download(from: source, to: destination, expectedSHA256: wrong)
            XCTFail("expected a checksum mismatch")
        } catch let error as DecanterError {
            guard case .checksumMismatch(let expected, let actual) = error else {
                return XCTFail("unexpected error \(error)")
            }
            XCTAssertEqual(expected, wrong)
            XCTAssertEqual(actual, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: destination.deletingLastPathComponent().path)
        XCTAssertEqual(leftovers, [])
    }

    func testDownloaderMissingSourceThrows() async {
        let missing = tempRoot.appendingPathComponent("does-not-exist.bin")
        let destination = tempRoot.appendingPathComponent("dl/file.bin")
        do {
            try await Downloader().download(from: missing, to: destination)
            XCTFail("expected an error")
        } catch {
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testHomebrewCaskLinkResolvesToAppBundle() throws {
        let appWineRoot = tempRoot.appendingPathComponent("Applications/Wine Stable.app/Contents/Resources/wine",
                                                          isDirectory: true)
        try makeFakeWineRoot(at: appWineRoot)
        let brew = tempRoot.appendingPathComponent("brew", isDirectory: true)
        let brewBin = brew.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: brewBin, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: brewBin.appendingPathComponent("wine").path,
            withDestinationPath: appWineRoot.appendingPathComponent("bin/wine").path)

        let runtime = try XCTUnwrap(RuntimeDiscovery.homebrewRuntime(prefix: brew))
        XCTAssertEqual(runtime.kind, .appBundle)
        XCTAssertEqual(runtime.name, "Wine Stable")
        XCTAssertEqual(resolved(runtime.root), resolved(appWineRoot))

        // A formula-style install (a real binary in the prefix) stays a Homebrew runtime.
        let formula = tempRoot.appendingPathComponent("formula", isDirectory: true)
        try makeFakeWineRoot(at: formula)
        let plain = try XCTUnwrap(RuntimeDiscovery.homebrewRuntime(prefix: formula))
        XCTAssertEqual(plain.kind, .homebrew)
        XCTAssertEqual(resolved(plain.root), resolved(formula))
    }

    // MARK: - Install (offline, from a local tar archive)

    func testInstallFromLocalArchive() async throws {
        // Build "Wine Test.app/Contents/Resources/wine/bin/wine" and pack it with tar.
        let staging = tempRoot.appendingPathComponent("pack", isDirectory: true)
        let appWineRoot = staging.appendingPathComponent("Wine Test.app/Contents/Resources/wine",
                                                         isDirectory: true)
        try makeFakeWineRoot(at: appWineRoot)
        let archive = tempRoot.appendingPathComponent("wine-stable-99.0-osx64.tar")
        let tar = RuntimeInstaller.tarCommand()
        let packed = try await RuntimeInstaller.runTool(
            tar.executable,
            tar.arguments + ["-cf", archive.path, "-C", staging.path, "Wine Test.app"])
        if packed.status != 0 {
            throw XCTSkip("tar is not usable here: \(packed.output)")
        }

        let paths = makePaths()
        let checksum = try SHA256.hex(ofFileAt: archive)
        let release = RuntimeRelease(id: "wine-stable-99.0", name: "Wine Stable 99.0", version: "99.0",
                                     channel: "stable", downloadURL: archive,
                                     sizeBytes: nil, sha256: checksum)
        let installer = RuntimeInstaller(paths: paths)
        let runtime = try await installer.install(release)

        XCTAssertEqual(runtime.id, "managed:wine-stable-99.0")
        XCTAssertEqual(runtime.kind, .managed)
        XCTAssertEqual(runtime.version, "99.0")
        XCTAssertEqual(runtime.root.lastPathComponent, "wine")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: runtime.wineBinary.path))

        let installDir = paths.runtimesRoot.appendingPathComponent("wine-stable-99.0", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: installDir.appendingPathComponent("runtime.json").path))
        // The source archive is untouched; the downloaded copy is cleaned up.
        XCTAssertTrue(FileManager.default.fileExists(atPath: archive.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: paths.downloadsRoot.appendingPathComponent(archive.lastPathComponent).path))
        // No staging leftovers.
        let entries = try FileManager.default.contentsOfDirectory(atPath: paths.runtimesRoot.path)
        XCTAssertEqual(entries, ["wine-stable-99.0"])

        let discovered = RuntimeDiscovery(paths: paths, searchRoots: []).discover()
        XCTAssertEqual(discovered.map { $0.id }, ["managed:wine-stable-99.0"])
        XCTAssertEqual(discovered.first?.name, "Wine Stable 99.0")
        XCTAssertEqual(discovered.first.map { resolved($0.root) }, resolved(runtime.root))

        try installer.uninstall(runtime)
        XCTAssertFalse(FileManager.default.fileExists(atPath: installDir.path))
        XCTAssertEqual(RuntimeDiscovery(paths: paths, searchRoots: []).discover(), [])
    }

    func testInstallRejectsArchiveWithoutWine() async throws {
        let staging = tempRoot.appendingPathComponent("pack-empty", isDirectory: true)
        let docs = staging.appendingPathComponent("docs", isDirectory: true)
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data("readme".utf8).write(to: docs.appendingPathComponent("README"))
        let archive = tempRoot.appendingPathComponent("wine-stable-98.0-osx64.tar")
        let tar = RuntimeInstaller.tarCommand()
        let packed = try await RuntimeInstaller.runTool(
            tar.executable, tar.arguments + ["-cf", archive.path, "-C", staging.path, "docs"])
        if packed.status != 0 {
            throw XCTSkip("tar is not usable here: \(packed.output)")
        }

        let paths = makePaths()
        let release = RuntimeRelease(id: "wine-stable-98.0", name: "Wine Stable 98.0", version: "98.0",
                                     channel: "stable", downloadURL: archive)
        do {
            _ = try await RuntimeInstaller(paths: paths).install(release, allowUnverified: true)
            XCTFail("expected an error")
        } catch let error as DecanterError {
            guard case .invalidFile = error else { return XCTFail("unexpected error \(error)") }
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: paths.runtimesRoot.path)
        XCTAssertEqual(entries, [])
    }

    func testInstallRefusesReleaseWithoutChecksum() async throws {
        let paths = makePaths()
        let archive = tempRoot.appendingPathComponent("wine-stable-97.0-osx64.tar")
        try Data("not downloaded".utf8).write(to: archive)
        let release = RuntimeRelease(id: "wine-stable-97.0", name: "Wine Stable 97.0", version: "97.0",
                                     channel: "stable", downloadURL: archive)
        XCTAssertFalse(RuntimeInstaller.isVerifiable(release))
        do {
            _ = try await RuntimeInstaller(paths: paths).install(release)
            XCTFail("expected an error")
        } catch let error as DecanterError {
            guard case .unsupported = error else { return XCTFail("unexpected error \(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: paths.downloadsRoot.appendingPathComponent(archive.lastPathComponent).path))
    }

    // MARK: - Hardened extraction (hand-built ustar archives)

    private struct TarEntry {
        enum Kind: UInt8 { case file = 0x30, symlink = 0x32, directory = 0x35 }
        var name: String
        var kind: Kind
        var contents: Data = Data()
        var linkName: String = ""
        var mode: Int = 0o644
    }

    /// A minimal POSIX ustar archive: 512-byte headers, data padded to 512, two zero blocks.
    /// Built by hand so names such as "../evil" can be stored verbatim on any host.
    private func makeTar(_ entries: [TarEntry]) -> Data {
        func field(_ value: String, _ length: Int) -> [UInt8] {
            var bytes = Array(value.utf8.prefix(length))
            bytes += [UInt8](repeating: 0, count: length - bytes.count)
            return bytes
        }
        func octal(_ value: Int, _ length: Int) -> [UInt8] {
            let digits = String(value, radix: 8)
            let padded = String(repeating: "0", count: max(0, length - 1 - digits.count)) + digits
            return Array(padded.utf8) + [0]
        }
        var archive = Data()
        for entry in entries {
            var header: [UInt8] = []
            header += field(entry.name, 100)
            header += octal(entry.mode, 8)
            header += octal(0, 8)            // uid
            header += octal(0, 8)            // gid
            header += octal(entry.kind == .file ? entry.contents.count : 0, 12)
            header += octal(1_700_000_000, 12)
            header += [UInt8](repeating: 0x20, count: 8) // checksum placeholder
            header += [entry.kind.rawValue]
            header += field(entry.linkName, 100)
            header += Array("ustar".utf8) + [0]
            header += Array("00".utf8)
            header += field("user", 32)
            header += field("group", 32)
            header += octal(0, 8)
            header += octal(0, 8)
            header += field("", 155)
            header += [UInt8](repeating: 0, count: 512 - header.count)
            let sum = header.reduce(0) { $0 + Int($1) }
            let checksum = Array(String(format: "%06o", sum).utf8) + [0, 0x20]
            header.replaceSubrange(148..<156, with: checksum)
            archive.append(contentsOf: header)
            if entry.kind == .file {
                archive.append(entry.contents)
                let remainder = entry.contents.count % 512
                if remainder != 0 {
                    archive.append(contentsOf: [UInt8](repeating: 0, count: 512 - remainder))
                }
            }
        }
        archive.append(contentsOf: [UInt8](repeating: 0, count: 1024))
        return archive
    }

    private func wineEntries(top: String = "Wine Test.app") -> [TarEntry] {
        return [
            TarEntry(name: "\(top)/", kind: .directory, mode: 0o755),
            TarEntry(name: "\(top)/bin/", kind: .directory, mode: 0o755),
            TarEntry(name: "\(top)/bin/wine", kind: .file,
                     contents: Data("#!/bin/sh\necho wine-10.0\n".utf8), mode: 0o755),
        ]
    }

    /// Installs `entries` as a verified local release; returns the thrown error, if any.
    private func installArchive(_ entries: [TarEntry], id: String) async throws -> (DecanterPaths, Error?) {
        let archive = tempRoot.appendingPathComponent("\(id)-osx64.tar")
        try makeTar(entries).write(to: archive)
        let paths = makePaths()
        let release = RuntimeRelease(id: id, name: id, version: "1.0", channel: "stable",
                                     downloadURL: archive, sizeBytes: nil,
                                     sha256: try SHA256.hex(ofFileAt: archive))
        do {
            _ = try await RuntimeInstaller(paths: paths).install(release)
            return (paths, nil)
        } catch {
            return (paths, error)
        }
    }

    private func assertInvalidFileAndCleanedUp(_ result: (DecanterPaths, Error?),
                                               file: StaticString = #filePath, line: UInt = #line) throws {
        let (paths, error) = result
        guard let decanterError = error as? DecanterError, case .invalidFile = decanterError else {
            return XCTFail("expected .invalidFile, got \(String(describing: error))", file: file, line: line)
        }
        // No staging folder or half-installed runtime is left behind; the download is removed.
        let entries = try FileManager.default.contentsOfDirectory(atPath: paths.runtimesRoot.path)
        XCTAssertEqual(entries, [], file: file, line: line)
        let downloads = try FileManager.default.contentsOfDirectory(atPath: paths.downloadsRoot.path)
        XCTAssertEqual(downloads, [], file: file, line: line)
    }

    func testHandBuiltArchiveInstalls() async throws {
        var entries = wineEntries()
        // Links that stay inside the runtime are fine (Wine builds use them for dylibs).
        entries.append(TarEntry(name: "Wine Test.app/lib/", kind: .directory, mode: 0o755))
        entries.append(TarEntry(name: "Wine Test.app/lib/libwine.1.0.dylib", kind: .file,
                                contents: Data("lib".utf8)))
        entries.append(TarEntry(name: "Wine Test.app/lib/libwine.dylib", kind: .symlink,
                                linkName: "libwine.1.0.dylib"))
        entries.append(TarEntry(name: "Wine Test.app/bin/wine-link", kind: .symlink, linkName: "../bin/wine"))
        let (paths, error) = try await installArchive(entries, id: "wine-stable-96.0")
        XCTAssertNil(error)
        let entriesAfter = try FileManager.default.contentsOfDirectory(atPath: paths.runtimesRoot.path)
        XCTAssertEqual(entriesAfter, ["wine-stable-96.0"])
    }

    func testArchiveWithDotDotEntryIsRejected() async throws {
        var entries = wineEntries()
        entries.append(TarEntry(name: "../evil", kind: .file, contents: Data("pwned".utf8)))
        let result = try await installArchive(entries, id: "wine-stable-95.0")
        try assertInvalidFileAndCleanedUp(result)
        // Nothing was written next to the runtimes folder.
        let (paths, _) = result
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: paths.runtimesRoot.deletingLastPathComponent().appendingPathComponent("evil").path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: paths.runtimesRoot.appendingPathComponent("evil").path))
    }

    func testArchiveWithNestedDotDotEntryIsRejected() async throws {
        var entries = wineEntries()
        entries.append(TarEntry(name: "Wine Test.app/../../evil", kind: .file, contents: Data("x".utf8)))
        try assertInvalidFileAndCleanedUp(try await installArchive(entries, id: "wine-stable-94.0"))
    }

    func testArchiveWithEscapingSymlinkIsRejected() async throws {
        var entries = wineEntries()
        entries.append(TarEntry(name: "Wine Test.app/link", kind: .symlink, linkName: "../../outside"))
        try assertInvalidFileAndCleanedUp(try await installArchive(entries, id: "wine-stable-93.0"))
    }

    func testArchiveWithAbsoluteSymlinkIsRejected() async throws {
        var entries = wineEntries()
        entries.append(TarEntry(name: "Wine Test.app/home", kind: .symlink, linkName: "/Users"))
        try assertInvalidFileAndCleanedUp(try await installArchive(entries, id: "wine-stable-92.0"))
    }

    func testIsSafeArchiveEntry() {
        XCTAssertTrue(RuntimeInstaller.isSafeArchiveEntry("Wine Stable.app/Contents/Resources/wine/bin/wine"))
        XCTAssertTrue(RuntimeInstaller.isSafeArchiveEntry("./wine/bin/wine"))
        XCTAssertTrue(RuntimeInstaller.isSafeArchiveEntry("wine/..foo/bar..")) // not a ".." component
        XCTAssertFalse(RuntimeInstaller.isSafeArchiveEntry("../evil"))
        XCTAssertFalse(RuntimeInstaller.isSafeArchiveEntry("a/../../evil"))
        XCTAssertFalse(RuntimeInstaller.isSafeArchiveEntry("a/.."))
        XCTAssertFalse(RuntimeInstaller.isSafeArchiveEntry("/etc/passwd"))
        XCTAssertFalse(RuntimeInstaller.isSafeArchiveEntry("..\\evil"))
    }

    func testSymlinkStaysInside() throws {
        let root = tempRoot.appendingPathComponent("tree", isDirectory: true)
        let sub = root.appendingPathComponent("a/b", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let link = base.appendingPathComponent("a/b/link")
        XCTAssertTrue(RuntimeInstaller.symlinkStaysInside(link: link, target: "../x", root: base))
        XCTAssertTrue(RuntimeInstaller.symlinkStaysInside(link: link, target: "../../a", root: base))
        XCTAssertFalse(RuntimeInstaller.symlinkStaysInside(link: link, target: "../../../x", root: base))
        XCTAssertFalse(RuntimeInstaller.symlinkStaysInside(link: link, target: "/etc", root: base))
        XCTAssertFalse(RuntimeInstaller.symlinkStaysInside(link: link, target: "", root: base))
        // A chain: inner link to an outside folder, outer link to the inner one.
        let outside = tempRoot.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: base.appendingPathComponent("a/escape").path,
                                                   withDestinationPath: outside.path)
        XCTAssertFalse(RuntimeInstaller.symlinkStaysInside(link: link, target: "../escape", root: base))
        // Prefix strings are not enough: "tree-other" is not inside "tree".
        XCTAssertFalse(RuntimeInstaller.isInside(base.path + "-other/x", root: base.path))
    }

    func testCatalogSkipsNonHTTPSAssets() throws {
        let json = """
        [{"tag_name":"v1","draft":false,"assets":[
          {"name":"wine-stable-10.0-osx64.tar.xz","browser_download_url":"http://example.com/wine-stable-10.0-osx64.tar.xz","size":1},
          {"name":"wine-devel-10.1-osx64.tar.xz","browser_download_url":"https://example.com/wine-devel-10.1-osx64.tar.xz","size":1}
        ]}]
        """
        let releases = try RuntimeCatalog.parseGitHubReleases(Data(json.utf8))
        XCTAssertEqual(releases.map { $0.id }, ["wine-devel-10.1"])
        XCTAssertTrue(releases.allSatisfy { $0.downloadURL.scheme == "https" })
    }

    func testGitHubTokenFromEnvironment() {
        XCTAssertNil(RuntimeCatalog.gitHubToken(from: [:]))
        XCTAssertEqual(RuntimeCatalog.gitHubToken(from: ["GITHUB_TOKEN": " ghp_abc123 "]), "ghp_abc123")
        XCTAssertEqual(RuntimeCatalog.gitHubToken(from: ["GH_TOKEN": "gho_x"]), "gho_x")
        XCTAssertNil(RuntimeCatalog.gitHubToken(from: ["GITHUB_TOKEN": "bad\r\nX-Injected: 1"]))
    }

    func testRateLimitMessage() {
        XCTAssertTrue(RuntimeCatalog.describeFailure(status: 403, remaining: "0").contains("GITHUB_TOKEN"))
        XCTAssertEqual(RuntimeCatalog.describeFailure(status: 500, remaining: nil), "GitHub API returned HTTP 500")
    }

    /// Asset names as published upstream in December 2026.
    func testParsesCurrentUpstreamAssetNames() {
        XCTAssertEqual(RuntimeCatalog.parseAssetName("wine-stable-11.0_1-macos-x64.tar.xz")?.channel, "stable")
        XCTAssertEqual(RuntimeCatalog.parseAssetName("wine-stable-11.0_1-macos-x64.tar.xz")?.version, "11.0_1")
        XCTAssertEqual(RuntimeCatalog.parseAssetName("wine-devel-11.23-macos-x64.tar.xz")?.version, "11.23")
        XCTAssertEqual(RuntimeCatalog.parseAssetName("wine-staging-11.6_1-macos-x64.tar.xz")?.channel, "staging")
        XCTAssertEqual(RuntimeCatalog.parseAssetName("wine-stable-10.0-osx64.tar.xz")?.version, "10.0")
        XCTAssertNil(RuntimeCatalog.parseAssetName("wine-stable-11.0-rc1-macos-x64.tar.xz"))
        XCTAssertNil(RuntimeCatalog.parseAssetName("wine-stable-11.0 x-macos-x64.tar.xz"))
        XCTAssertNil(RuntimeCatalog.parseAssetName("wine-stable-11.0-macos-arm64.tar.xz"))
    }

    func testCurrentUpstreamReleaseJSONYieldsVerifiedBuilds() throws {
        let json = """
        [{"tag_name":"11.23","draft":false,"prerelease":false,"assets":[
          {"name":"wine-devel-11.23-macos-x64.tar.xz","size":1,"browser_download_url":"https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.23/wine-devel-11.23-macos-x64.tar.xz","digest":"sha256:65b8b5c9a3efce2c9048e3f1210d2e16800266fd641b4ed608a74332fad23a40"}]},
         {"tag_name":"11.0_1","draft":false,"prerelease":false,"assets":[
          {"name":"wine-stable-11.0_1-macos-x64.tar.xz","size":2,"browser_download_url":"https://github.com/Gcenx/macOS_Wine_builds/releases/download/11.0_1/wine-stable-11.0_1-macos-x64.tar.xz","digest":"sha256:b50dc50ec7f41d58b115a6b685d4d1315ba3c797bd3aa0f49213f2703cb82388"}]}]
        """
        let releases = try RuntimeCatalog.parseGitHubReleases(Data(json.utf8))
        XCTAssertEqual(Set(releases.map(\.id)), ["wine-devel-11.23", "wine-stable-11.0_1"])
        XCTAssertTrue(releases.allSatisfy { $0.sha256?.count == 64 })
        XCTAssertTrue(releases.allSatisfy { RuntimeInstaller.isVerifiable($0) })
    }
}
