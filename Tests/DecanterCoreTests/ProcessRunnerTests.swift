import XCTest
@testable import DecanterCore

final class ProcessRunnerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-runner-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private let sh = URL(fileURLWithPath: "/bin/sh")

    func testRunCapturesOutputAndStatus() async throws {
        let spec = ProcessSpec(executable: sh, arguments: ["-c", "echo hi; echo err 1>&2; exit 3"])
        let result = try await ProcessRunner().run(spec)
        XCTAssertEqual(result.status, 3)
        XCTAssertTrue(result.output.contains("hi"))
        XCTAssertTrue(result.output.contains("err"))
    }

    func testRunWritesLog() async throws {
        let log = root.appendingPathComponent("logs/sub/run.log")
        try? FileManager.default.removeItem(at: log)
        let spec = ProcessSpec(executable: sh, arguments: ["-c", "echo first"])
        _ = try await ProcessRunner().run(spec, log: log)
        let spec2 = ProcessSpec(executable: sh, arguments: ["-c", "echo second 1>&2"])
        _ = try await ProcessRunner().run(spec2, log: log)
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(text.contains("first"))
        XCTAssertTrue(text.contains("second"))
    }

    func testRunUsesEnvironmentAndDirectory() async throws {
        let spec = ProcessSpec(executable: sh, arguments: ["-c", "echo \"$DECANTER_TEST_VAR\"; pwd"],
                               environment: ["DECANTER_TEST_VAR": "value42", "PATH": "/usr/bin:/bin"],
                               currentDirectory: root)
        let result = try await ProcessRunner().run(spec)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("value42"))
        XCTAssertTrue(result.output.contains(root.lastPathComponent))
    }

    func testRunLargeOutputDoesNotDeadlock() async throws {
        // ~1 MB of output: far more than a pipe buffer.
        let spec = ProcessSpec(executable: sh,
                               arguments: ["-c", "i=0; while [ $i -lt 20000 ]; do echo 0123456789012345678901234567890123456789012345678; i=$((i+1)); done"])
        let result = try await ProcessRunner().run(spec)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.output.count, 20000 * 50)
    }

    func testRunThrowsForMissingExecutable() async {
        let spec = ProcessSpec(executable: URL(fileURLWithPath: "/nonexistent/decanter-binary"))
        do {
            _ = try await ProcessRunner().run(spec)
            XCTFail("expected an error")
        } catch {
            // expected
        }
    }

    func testSpawnWritesLog() throws {
        let log = root.appendingPathComponent("spawn.log")
        let spec = ProcessSpec(executable: sh, arguments: ["-c", "echo spawned"])
        let process = try ProcessRunner().spawn(spec, log: log)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        let text = try String(contentsOf: log, encoding: .utf8)
        XCTAssertTrue(text.contains("spawned"))
    }

    func testCommandLineQuoting() {
        let spec = ProcessSpec(executable: URL(fileURLWithPath: "/opt/wine/bin/wine"),
                               arguments: ["C:\\Program Files\\x.exe", "plain-arg_1.0", "it's", "", "a=b:c,d+e@f%g"])
        XCTAssertEqual(spec.commandLine,
                       "/opt/wine/bin/wine 'C:\\Program Files\\x.exe' plain-arg_1.0 'it'\\''s' '' a=b:c,d+e@f%g")
        XCTAssertEqual(ProcessSpec.shellQuote("$HOME"), "'$HOME'")
        XCTAssertEqual(ProcessSpec.shellQuote("a b"), "'a b'")
    }
}
