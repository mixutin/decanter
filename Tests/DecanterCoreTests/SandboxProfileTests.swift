import XCTest
@testable import DecanterCore

final class SandboxProfileTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var runtime: WineRuntime!

    override func setUpWithError() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory
            .appendingPathComponent("decanter-profile-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        let runtimeRoot = home.appendingPathComponent("Decanter/Runtimes/wine", isDirectory: true)
        try fm.createDirectory(at: runtimeRoot.appendingPathComponent("bin", isDirectory: true),
                               withIntermediateDirectories: true)
        runtime = WineRuntime(id: "custom:test", name: "Test", kind: .custom, root: runtimeRoot)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeBottle(_ settings: BottleSettings = BottleSettings()) throws -> Bottle {
        let bottle = Bottle(name: "B", settings: settings,
                            url: home.appendingPathComponent("Decanter/Bottles/B", isDirectory: true))
        try FileManager.default.createDirectory(at: bottle.driveC, withIntermediateDirectories: true)
        return bottle
    }

    private func q(_ url: URL) -> String { SandboxProfile.quote(SafePath.resolved(url).path) }

    func testProfileContainsRules() throws {
        let bottle = try makeBottle()
        let profile = SandboxProfile.make(bottle: bottle, runtime: runtime, home: home)
        let lines = profile.components(separatedBy: "\n")

        XCTAssertEqual(lines.first, "(version 1)")
        XCTAssertTrue(lines.contains("(allow default)"))
        XCTAssertTrue(lines.contains("(deny file-write*)"))
        XCTAssertTrue(lines.contains("    (subpath \(q(bottle.prefixURL)))"))
        XCTAssertTrue(lines.contains("    (subpath \"/private/tmp\")"))
        XCTAssertTrue(lines.contains("    (subpath \"/private/var/folders\")"))
        XCTAssertTrue(lines.contains("    (literal \"/dev/null\")"))
        XCTAssertTrue(lines.contains("    (subpath \"/dev/fd\"))"), "last writable entry closes the rule")
        XCTAssertFalse(profile.contains("(subpath \"/dev\")"), "not all of /dev (other terminals)")
        XCTAssertTrue(lines.contains("(deny file-link)"))
        // The bottle folder (bottle.json) is not writable: no rule names it.
        XCTAssertFalse(profile.contains("(subpath \(q(bottle.url)))"))
        XCTAssertFalse(profile.contains(q(bottle.configURL)))

        XCTAssertTrue(lines.contains("(deny file-read-data"))
        XCTAssertTrue(lines.contains("    (subpath \(q(home)))"))
        XCTAssertTrue(lines.contains("    (subpath \"/Volumes\"))"))
        XCTAssertTrue(lines.contains("    (literal \(q(home)))"))
        XCTAssertTrue(lines.contains("    (subpath \(q(runtime.root)))"))
        XCTAssertTrue(lines.contains { $0.contains(q(home.appendingPathComponent("Library/Fonts"))) })

        XCTAssertTrue(lines.contains("(deny process-exec"))
        for path in ["/usr/bin/osascript", "/bin/launchctl", "/usr/bin/open", "/usr/bin/crontab"] {
            XCTAssertTrue(profile.contains("(literal \"\(path)\")"), path)
        }
        // No exec from writable places; the runtime is allowed again afterwards; helpers last.
        let execDeny = try XCTUnwrap(lines.firstIndex(of: "(deny process-exec"))
        XCTAssertEqual(lines[execDeny + 1], "    (subpath \(q(bottle.prefixURL)))")
        XCTAssertTrue(lines[execDeny...].contains("    (subpath \"/private/tmp\")"))
        let execAllow = try XCTUnwrap(lines.firstIndex(of: "(allow process-exec"))
        XCTAssertGreaterThan(execAllow, execDeny)
        XCTAssertTrue(lines[execAllow + 1].hasPrefix("    (subpath \(q(runtime.root))"))
        let helperDeny = try XCTUnwrap(lines.lastIndex(of: "(deny process-exec"))
        XCTAssertGreaterThan(helperDeny, execAllow)
        for rule in ["(deny appleevent-send)", "(deny user-preference-write)", "(deny user-preference-read)",
                     "(deny job-creation)", "(deny lsopen)", "(deny hid-control)"] {
            XCTAssertTrue(lines.contains(rule), rule)
        }
        XCTAssertTrue(profile.contains("(preference-domain \"kCFPreferencesAnyApplication\")"))
        XCTAssertTrue(profile.contains("(global-name-regex #\"^com\\.apple\\.coreservices\\.sharedfilelistd\")"))
        XCTAssertFalse(profile.contains("pasteboard"), "clipboard stays on by default")
        // Unix sockets: all denied, then the system log, this bottle's wineserver and DNS.
        XCTAssertTrue(lines.contains("(deny network-outbound (remote unix-socket (path-regex #\"^/\")))"))
        let server = try XCTUnwrap(SandboxProfile.wineServerDirectory(prefix: bottle.prefixURL, uid: 501))
        XCTAssertTrue(server.hasPrefix("/private/tmp/.wine-501/server-"))
        let profile501 = SandboxProfile.make(bottle: bottle, runtime: runtime, home: home, uid: 501)
        XCTAssertTrue(profile501.contains("(deny file-write* (subpath \"/private/tmp/.wine-501\"))"))
        XCTAssertTrue(profile501.contains("(allow file-write* (subpath \(SandboxProfile.quote(server))))"))
        XCTAssertTrue(profile501.contains("(remote unix-socket (path-literal \(SandboxProfile.quote(server + "/socket")))"))
        XCTAssertTrue(profile.contains("(remote unix-socket (path-literal \"/private/var/run/mDNSResponder\"))"))
        XCTAssertFalse(profile.contains("remote ip"), "network stays on by default")
        // The home folder is also denied through the firmlink path and in any letter case.
        XCTAssertTrue(profile.contains("(subpath \(SandboxProfile.quote("/System/Volumes/Data" + SafePath.resolved(home).path)))"))
        XCTAssertTrue(profile.contains("(regex #\"^"))

        // Allow rules come after the matching deny (in SBPL the last matching rule wins).
        let denyWrite = try XCTUnwrap(lines.firstIndex(of: "(deny file-write*)"))
        let allowWrite = try XCTUnwrap(lines.firstIndex(of: "(allow file-write*"))
        XCTAssertLessThan(denyWrite, allowWrite)
        let denyRead = try XCTUnwrap(lines.firstIndex(of: "(deny file-read-data"))
        let allowRead = try XCTUnwrap(lines.firstIndex(of: "(allow file-read-data"))
        XCTAssertLessThan(denyRead, allowRead)

        // Balanced parentheses outside string literals.
        var depth = 0
        var inString = false
        var escaped = false
        for c in profile {
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            if c == ";" { continue }
            if c == "\"" { inString = true } else if c == "(" { depth += 1 } else if c == ")" { depth -= 1 }
            XCTAssertGreaterThanOrEqual(depth, 0)
        }
        XCTAssertEqual(depth, 0)
        XCTAssertEqual(profile, SandboxProfile.make(bottle: bottle, runtime: runtime, home: home), "deterministic")
    }

    func testNetworkRulesToggle() throws {
        var settings = BottleSettings()
        settings.networkAccess = false
        let profile = SandboxProfile.make(bottle: try makeBottle(settings), runtime: runtime, home: home)
        XCTAssertTrue(profile.contains("(deny network-outbound (remote ip \"*:*\"))"))
        XCTAssertTrue(profile.contains("(deny network-inbound (local ip \"*:*\"))"))
        XCTAssertTrue(profile.contains("(deny network-bind (local ip \"*:*\"))"))
        XCTAssertFalse(profile.contains("mDNSResponder"), "no DNS with the network off")
        XCTAssertTrue(profile.contains("(subpath \"/net\")"))
        XCTAssertTrue(profile.contains("(remote unix-socket (path-regex #\"^/\"))"), "Unix sockets are restricted either way")
    }

    func testSharedFoldersAreReadableNotWritable() throws {
        let shared = root.appendingPathComponent("Shared Stuff", isDirectory: true)
        try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
        var settings = BottleSettings()
        settings.sharedFolders = [shared.path, "relative/ignored"]
        let bottle = try makeBottle(settings)
        let extraWritable = root.appendingPathComponent("w", isDirectory: true)
        let profile = SandboxProfile.make(bottle: bottle, runtime: runtime, home: home,
                                          extraReadable: [root.appendingPathComponent("r")],
                                          extraWritable: [extraWritable])
        let readStart = try XCTUnwrap(profile.range(of: "(allow file-read-data"))
        let writeStart = try XCTUnwrap(profile.range(of: "(allow file-write*"))
        let readSection = String(profile[readStart.lowerBound...])
        let writeSection = String(profile[writeStart.lowerBound..<readStart.lowerBound])
        XCTAssertTrue(readSection.contains(q(shared)))
        XCTAssertFalse(writeSection.contains(q(shared)))
        XCTAssertFalse(profile.contains("relative/ignored"))
        XCTAssertTrue(readSection.contains(q(root.appendingPathComponent("r"))))
        XCTAssertTrue(writeSection.contains(q(extraWritable)))
    }

    func testClipboardOff() throws {
        var settings = BottleSettings()
        settings.clipboardAccess = false
        let profile = SandboxProfile.make(bottle: try makeBottle(settings), runtime: runtime, home: home)
        XCTAssertTrue(profile.contains("(deny mach-lookup (global-name \"com.apple.pasteboard.1\"))"))
    }

    func testRefusedSharedFoldersAreDropped() throws {
        var settings = BottleSettings()
        settings.sharedFolders = ["/", home.path, home.deletingLastPathComponent().path]
        let profile = SandboxProfile.make(bottle: try makeBottle(settings), runtime: runtime, home: home)
        let readStart = try XCTUnwrap(profile.range(of: "(allow file-read-data"))
        let readEnd = try XCTUnwrap(profile.range(of: "(allow file-read-xattr"))
        let readSection = String(profile[readStart.lowerBound..<readEnd.lowerBound])
        XCTAssertFalse(readSection.contains("(subpath \"/\")"))
        XCTAssertFalse(readSection.contains("(subpath \(q(home)))"))
        XCTAssertFalse(readSection.contains("(subpath \(q(home.deletingLastPathComponent())))"))
    }

    func testCaseInsensitiveRegex() {
        XCTAssertEqual(SandboxProfile.caseInsensitiveRegex("/Users/a.b"), "/[Uu][Ss][Ee][Rr][Ss]/[Aa]\\.[Bb]")
        XCTAssertNil(SandboxProfile.caseInsensitiveRegex("/Users/\"x"))
        XCTAssertNil(SandboxProfile.caseInsensitiveRegex("/Users/jos\u{E9}"))
    }

    func testQuote() {
        XCTAssertEqual(SandboxProfile.quote("/a b/c"), "\"/a b/c\"")
        XCTAssertEqual(SandboxProfile.quote("a\"b\\c"), "\"a\\\"b\\\\c\"")
        XCTAssertEqual(SandboxProfile.quote("x\n(allow default)\r\0y"), "\"x(allow default)y\"")
        XCTAssertEqual(SandboxProfile.quote(""), "\"\"")
    }

    func testHostilePathCannotInjectRules() throws {
        let evil = home.appendingPathComponent("Decanter/Bottles/x\")\n(allow file-write* (subpath \"/\"))\n;", isDirectory: true)
        let bottle = Bottle(name: "evil", url: evil)
        let profile = SandboxProfile.make(bottle: bottle, runtime: runtime, home: home)
        XCTAssertFalse(profile.contains("\n(allow file-write* (subpath \"/\"))"))
    }

    func testIsSupportedOnlyOnMacOS() {
        #if os(macOS)
        XCTAssertEqual(SandboxProfile.isSupported, FileManager.default.isExecutableFile(atPath: "/usr/bin/sandbox-exec"))
        #else
        XCTAssertFalse(SandboxProfile.isSupported)
        #endif
    }
}

#if os(macOS)
/// Runs real /usr/bin/sandbox-exec with generated profiles. The test folder lives in the real home
/// folder (not in /var/folders or /tmp, which every profile leaves writable).
final class SandboxEnforcementTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    private var runtime: WineRuntime!
    private var bottle: Bottle!
    private var profileURL: URL!

    override func setUpWithError() throws {
        try XCTSkipUnless(SandboxProfile.isSupported, "sandbox-exec not available")
        let fm = FileManager.default
        root = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/DecanterSandboxTests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try Data("top secret".utf8).write(to: home.appendingPathComponent("secret.txt"))

        let runtimeRoot = home.appendingPathComponent("Decanter/Runtimes/fake", isDirectory: true)
        let bin = runtimeRoot.appendingPathComponent("bin", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let wine = bin.appendingPathComponent("wine")
        try Data("#!/bin/sh\nprintf '%s' \"$DYLD_FALLBACK_LIBRARY_PATH\" > \"$WINEPREFIX/ran.txt\"\n".utf8).write(to: wine)
        try fm.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: wine.path)
        runtime = WineRuntime(id: "custom:fake", name: "Fake", kind: .custom, root: runtimeRoot)

        bottle = Bottle(name: "B", url: home.appendingPathComponent("Decanter/Bottles/B", isDirectory: true))
        try fm.createDirectory(at: bottle.driveC, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: bottle.configURL)
        profileURL = root.appendingPathComponent("profile.sb")
    }

    override func tearDownWithError() throws {
        if let root = root { try? FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    private func sandboxed(_ command: String, settings: BottleSettings = BottleSettings()) async throws -> ProcessResult {
        var b = bottle!
        b.settings = settings
        let profile = SandboxProfile.make(bottle: b, runtime: runtime, home: home)
        try Data(profile.utf8).write(to: profileURL)
        let spec = ProcessSpec(executable: URL(fileURLWithPath: SandboxProfile.sandboxExecPath),
                               arguments: ["-f", profileURL.path, "/bin/sh", "-c", command])
        return try await ProcessRunner().run(spec)
    }

    private func q(_ url: URL) -> String { ProcessSpec.shellQuote(url.path) }

    func testProfileParsesAndTrueRuns() async throws {
        let result = try await sandboxed("/usr/bin/true")
        XCTAssertEqual(result.status, 0, result.output)
        var off = BottleSettings()
        off.networkAccess = false
        let offResult = try await sandboxed("/usr/bin/true", settings: off)
        XCTAssertEqual(offResult.status, 0, "network-off profile must parse: \(offResult.output)")
    }

    func testWritingInsidePrefixWorks() async throws {
        let file = bottle.driveC.appendingPathComponent("ok.txt")
        let result = try await sandboxed("echo hi > \(q(file))")
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    func testWritingBottleFolderFails() async throws {
        let evil = bottle.url.appendingPathComponent("evil.json")
        let result = try await sandboxed("echo x > \(q(evil))")
        XCTAssertNotEqual(result.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: evil.path))
        let overwrite = try await sandboxed("echo x > \(q(bottle.configURL))")
        XCTAssertNotEqual(overwrite.status, 0)
        XCTAssertEqual(try Data(contentsOf: bottle.configURL), Data("{}".utf8))
    }

    func testWritingHomeFails() async throws {
        let evil = home.appendingPathComponent("Library/LaunchAgents/evil.plist")
        let result = try await sandboxed("mkdir -p \(q(evil.deletingLastPathComponent())) && echo x > \(q(evil))")
        XCTAssertNotEqual(result.status, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: evil.path))
    }

    func testReadingHomeSecretFails() async throws {
        let result = try await sandboxed("cat \(q(home.appendingPathComponent("secret.txt")))")
        XCTAssertNotEqual(result.status, 0)
        XCTAssertFalse(result.output.contains("top secret"))
    }

    func testHardLinkDoesNotExposeHomeFile() async throws {
        let link = bottle.driveC.appendingPathComponent("linked.txt")
        let result = try await sandboxed(
            "ln \(q(home.appendingPathComponent("secret.txt"))) \(q(link)) 2>/dev/null; cat \(q(link)) 2>/dev/null; echo x >> \(q(link)) 2>/dev/null; true")
        XCTAssertFalse(result.output.contains("top secret"), "a hard link must not expose a file from home")
        XCTAssertEqual(try Data(contentsOf: home.appendingPathComponent("secret.txt")), Data("top secret".utf8))
    }

    func testOsascriptIsBlocked() async throws {
        let result = try await sandboxed("/usr/bin/osascript -e 'return 1'")
        XCTAssertNotEqual(result.status, 0, result.output)
    }

    func testNetworkOffBlocksCurl() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/curl"), "curl missing")
        var off = BottleSettings()
        off.networkAccess = false
        let parses = try await sandboxed("/usr/bin/true", settings: off)
        XCTAssertEqual(parses.status, 0, parses.output)
        let result = try await sandboxed("/usr/bin/curl -sS -m 5 -o /dev/null https://example.com", settings: off)
        XCTAssertNotEqual(result.status, 0, result.output)
    }

    func testCopiedLaunchctlCannotRunFromTemp() async throws {
        let copy = "/private/tmp/decanter-lc-\(UUID().uuidString.prefix(8))"
        defer { try? FileManager.default.removeItem(atPath: copy) }
        let result = try await sandboxed("cp /bin/launchctl \(copy) && \(copy) version")
        XCTAssertNotEqual(result.status, 0, "a copy of launchctl in /tmp must not start: \(result.output)")
    }

    func testProgramsInPrefixCannotBeExecuted() async throws {
        let script = bottle.driveC.appendingPathComponent("x.sh")
        try Data("#!/bin/sh\necho escaped\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o755)], ofItemAtPath: script.path)
        let result = try await sandboxed(q(script))
        XCTAssertNotEqual(result.status, 0)
        XCTAssertFalse(result.output.contains("escaped"))
    }

    func testOpenCommandFileIsBlocked() async throws {
        let file = "/private/tmp/decanter-\(UUID().uuidString.prefix(8)).command"
        defer { try? FileManager.default.removeItem(atPath: file) }
        let result = try await sandboxed("printf '#!/bin/sh\\ntrue\\n' > \(file) && chmod +x \(file) && /usr/bin/open \(file)")
        XCTAssertNotEqual(result.status, 0, result.output)
    }

    func testUnixSocketsOutsideTheBottleAreUnreachable() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/nc"), "nc missing")
        let name = "dct-\(UUID().uuidString.prefix(8)).sock"
        let socket = "/private/tmp/" + name
        defer { try? FileManager.default.removeItem(atPath: socket) }
        let listener = Process()
        listener.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        listener.arguments = ["-lU", socket]
        listener.standardOutput = FileHandle.nullDevice
        listener.standardError = FileHandle.nullDevice
        try listener.run()
        defer { listener.terminate() }
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: socket) {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let absolute = try await sandboxed("echo hi | /usr/bin/nc -U \(socket)")
        XCTAssertNotEqual(absolute.status, 0, "connect by absolute path must fail")
        let relative = try await sandboxed("cd /private/tmp && echo hi | /usr/bin/nc -U \(name)")
        XCTAssertNotEqual(relative.status, 0, "connect by relative path must fail")
    }

    func testHomeAliasesAreDenied() async throws {
        let secret = SafePath.resolved(home.appendingPathComponent("secret.txt")).path
        let upper = try await sandboxed("cat \(ProcessSpec.shellQuote(secret.uppercased()))")
        XCTAssertFalse(upper.output.contains("top secret"), "case-insensitive path must be denied too")
        let firmlink = try await sandboxed("cat \(ProcessSpec.shellQuote("/System/Volumes/Data" + secret))")
        XCTAssertFalse(firmlink.output.contains("top secret"), "firmlink path must be denied too")
    }

    func testClipboardOffProfileParses() async throws {
        var settings = BottleSettings()
        settings.clipboardAccess = false
        let result = try await sandboxed("/usr/bin/true", settings: settings)
        XCTAssertEqual(result.status, 0, result.output)
    }

    func testIsolatedSpecRunsWine() async throws {
        let store = BottleStore(paths: DecanterPaths(root: home.appendingPathComponent("Decanter", isDirectory: true)))
        let launcher = WineLauncher(store: store, homeDirectory: home)
        let raw = ProcessSpec(executable: runtime.wineBinary, arguments: [],
                              environment: ["WINEPREFIX": bottle.prefixURL.path,
                                            "DYLD_FALLBACK_LIBRARY_PATH": "/x/lib:/usr/lib",
                                            "PATH": "/usr/bin:/bin"])
        let spec = try launcher.isolatedSpec(raw, bottle: bottle, runtime: runtime)
        XCTAssertEqual(spec.executable.path, SandboxProfile.sandboxExecPath)
        XCTAssertEqual(Array(spec.arguments.prefix(2)), ["-f", launcher.sandboxProfileURL(for: bottle).path])
        let result = try await ProcessRunner().run(spec)
        XCTAssertEqual(result.status, 0, result.output)
        XCTAssertTrue(spec.arguments.contains("/usr/bin/env"))
        XCTAssertTrue(spec.arguments.contains("DYLD_FALLBACK_LIBRARY_PATH=/x/lib:/usr/lib"))
        // (The fake wine is a /bin/sh script, and macOS strips DYLD_* for /bin/sh itself, so
        // only check that it ran inside the prefix.)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bottle.prefixURL.appendingPathComponent("ran.txt").path))
    }
}
#endif
