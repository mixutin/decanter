import XCTest
@testable import DecanterCore

final class SHA256Tests: XCTestCase {
    private func hex(_ string: String) -> String {
        return SHA256.hex(of: Data(string.utf8))
    }

    func testEmptyString() {
        XCTAssertEqual(hex(""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testABC() {
        XCTAssertEqual(hex("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func test448BitMessage() {
        XCTAssertEqual(hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func test896BitMessage() {
        let message = "abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmno"
            + "ijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu"
        XCTAssertEqual(hex(message), "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1")
    }

    func testQuickBrownFox() {
        XCTAssertEqual(hex("The quick brown fox jumps over the lazy dog"),
                       "d7a8fbb307d7809469ca9abcb0082e4f8d5651e46d3cdb762d02d0bf37c9e592")
    }

    func testOneMillionA() {
        let data = Data(repeating: UInt8(ascii: "a"), count: 1_000_000)
        XCTAssertEqual(SHA256.hex(of: data), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testIncrementalUpdatesMatchOneShot() {
        let message = Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
        let expected = "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        for split in 0...message.count {
            var context = SHA256Context()
            context.update(message.subdata(in: 0..<split))
            context.update(message.subdata(in: split..<message.count))
            XCTAssertEqual(context.finalizeHex(), expected, "split at \(split)")
        }
        // Byte-at-a-time.
        var context = SHA256Context()
        for byte in message {
            context.update(Data([byte]))
        }
        XCTAssertEqual(context.finalizeHex(), expected)
    }

    func testPaddingBoundaries() {
        // Lengths around the 55/56/64-byte padding boundaries must match a byte-wise hash.
        for length in [55, 56, 57, 63, 64, 65, 119, 120, 128] {
            let data = Data(repeating: 0x61, count: length)
            var context = SHA256Context()
            for byte in data {
                context.update(Data([byte]))
            }
            XCTAssertEqual(SHA256.hex(of: data), context.finalizeHex(), "length \(length)")
        }
        XCTAssertEqual(SHA256.hex(of: Data(repeating: 0x61, count: 64)),
                       "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb")
    }

    func testFileHashingMatchesData() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-sha-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        // Larger than one 1 MiB read chunk, and not a multiple of 64.
        var bytes = [UInt8](repeating: 0, count: (1 << 20) + 12_345)
        for index in 0..<bytes.count {
            bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7)
        }
        let data = Data(bytes)
        let file = directory.appendingPathComponent("blob.bin")
        try data.write(to: file)
        XCTAssertEqual(try SHA256.hex(ofFileAt: file), SHA256.hex(of: data))

        let empty = directory.appendingPathComponent("empty.bin")
        try Data().write(to: empty)
        XCTAssertEqual(try SHA256.hex(ofFileAt: empty),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")

        let million = directory.appendingPathComponent("million.txt")
        try Data(repeating: UInt8(ascii: "a"), count: 1_000_000).write(to: million)
        XCTAssertEqual(try SHA256.hex(ofFileAt: million),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testMissingFileThrows() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("decanter-missing-\(UUID().uuidString)")
        XCTAssertThrowsError(try SHA256.hex(ofFileAt: missing))
    }
}
