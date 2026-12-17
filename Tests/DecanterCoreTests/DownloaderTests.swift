import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import DecanterCore

final class DownloaderTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-downloader-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root = tempRoot {
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func assertInsecure(_ urlString: String, file: StaticString = #filePath, line: UInt = #line) async {
        let url = URL(string: urlString)!
        let destination = tempRoot.appendingPathComponent("dl/out.bin")
        do {
            try await Downloader().download(from: url, to: destination)
            XCTFail("expected \(urlString) to be refused", file: file, line: line)
        } catch let error as DecanterError {
            guard case .downloadFailed(let why) = error else {
                return XCTFail("unexpected error \(error)", file: file, line: line)
            }
            XCTAssertTrue(why.contains("insecure URL"), why, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
        // Refused before anything touches the disk.
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.deletingLastPathComponent().path),
                       file: file, line: line)
    }

    func testPlainHTTPIsRefused() async {
        await assertInsecure("http://example.com/wine.tar.xz")
        await assertInsecure("HTTP://example.com/wine.tar.xz")
    }

    func testOtherSchemesAreRefused() async {
        await assertInsecure("ftp://example.com/wine.tar.xz")
        await assertInsecure("data:text/plain,hello")
        await assertInsecure("https:///no-host")
    }

    func testIsAllowed() {
        XCTAssertTrue(Downloader.isAllowed(URL(string: "https://github.com/x.tar.xz")!))
        XCTAssertTrue(Downloader.isAllowed(URL(string: "HTTPS://github.com/x.tar.xz")!))
        XCTAssertTrue(Downloader.isAllowed(URL(fileURLWithPath: "/tmp/x.tar")))
        XCTAssertFalse(Downloader.isAllowed(URL(string: "http://github.com/x.tar.xz")!))
        XCTAssertFalse(Downloader.isAllowed(URL(string: "ftp://github.com/x.tar.xz")!))
    }

    func testFileURLStillWorks() async throws {
        let source = tempRoot.appendingPathComponent("source.txt")
        try Data("abc".utf8).write(to: source)
        let destination = tempRoot.appendingPathComponent("out/abc.txt")
        try await Downloader().download(
            from: source, to: destination,
            expectedSHA256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(try Data(contentsOf: destination), Data("abc".utf8))
    }

    func testRedirectPolicy() {
        XCTAssertTrue(Downloader.isAllowedRedirect(URL(string: "https://objects.githubusercontent.com/a")!))
        XCTAssertFalse(Downloader.isAllowedRedirect(URL(string: "http://objects.githubusercontent.com/a")!))
        XCTAssertFalse(Downloader.isAllowedRedirect(URL(fileURLWithPath: "/etc/passwd")))
        XCTAssertFalse(Downloader.isAllowedRedirect(URL(string: "ftp://example.com/a")!))
        XCTAssertFalse(Downloader.isAllowedRedirect(nil))
    }

    func testDelegateStopsInsecureRedirect() {
        let source = URL(string: "https://example.com/file")!
        let delegate = StreamingDownloadDelegate(fileURL: tempRoot.appendingPathComponent("x.part"),
                                                 sourceURL: source, progress: nil)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: source) // never resumed
        let response = HTTPURLResponse(url: source, statusCode: 302, httpVersion: "HTTP/1.1",
                                       headerFields: ["Location": "http://example.com/file"])!

        let insecure = Box()
        delegate.urlSession(session, task: task, willPerformHTTPRedirection: response,
                            newRequest: URLRequest(url: URL(string: "http://example.com/file")!)) { request in
            insecure.called = true
            insecure.request = request
        }
        XCTAssertTrue(insecure.called)
        XCTAssertNil(insecure.request)

        let delegate2 = StreamingDownloadDelegate(fileURL: tempRoot.appendingPathComponent("y.part"),
                                                  sourceURL: source, progress: nil)
        let secure = Box()
        let target = URL(string: "https://cdn.example.com/file")!
        delegate2.urlSession(session, task: task, willPerformHTTPRedirection: response,
                             newRequest: URLRequest(url: target)) { request in
            secure.called = true
            secure.request = request
        }
        XCTAssertTrue(secure.called)
        XCTAssertEqual(secure.request?.url, target)
    }
}

private final class Box: @unchecked Sendable {
    var called = false
    var request: URLRequest?
}
