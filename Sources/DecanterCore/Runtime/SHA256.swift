import Foundation

/// Pure-Swift SHA-256 (FIPS 180-4). Used instead of CryptoKit so DecanterCore builds on Linux.
public enum SHA256 {
    /// Lowercase hex digest of `data`.
    public static func hex(of data: Data) -> String {
        var context = SHA256Context()
        context.update(data)
        return context.finalizeHex()
    }

    /// Lowercase hex digest of the file at `url`, read in 1 MiB chunks.
    public static func hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var context = SHA256Context()
        while true {
            guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            context.update(chunk)
        }
        return context.finalizeHex()
    }
}

/// Incremental SHA-256 state. Internal; exposed to tests via `@testable import`.
struct SHA256Context {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    private var state: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    /// Bytes not yet forming a full 64-byte block (always fewer than 64).
    private var pending: [UInt8] = []
    /// Total message length in bytes.
    private var totalLength: UInt64 = 0

    init() {}

    mutating func update(_ data: Data) {
        if data.isEmpty { return }
        let bytes = [UInt8](data)
        update(bytes: bytes)
    }

    mutating func update(bytes: [UInt8]) {
        let count = bytes.count
        if count == 0 { return }
        totalLength = totalLength &+ UInt64(count)
        var index = 0

        if !pending.isEmpty {
            let needed = 64 - pending.count
            let take = needed < count ? needed : count
            pending.append(contentsOf: bytes[0..<take])
            index = take
            if pending.count == 64 {
                let block = pending
                SHA256Context.compress(&state, block, 0)
                pending.removeAll(keepingCapacity: true)
            }
        }

        while count - index >= 64 {
            SHA256Context.compress(&state, bytes, index)
            index += 64
        }

        if index < count {
            pending.append(contentsOf: bytes[index..<count])
        }
    }

    /// Finishes the hash and returns the 32-byte digest. The context must not be reused.
    mutating func finalize() -> [UInt8] {
        let bitLength = totalLength &* 8
        let used = pending.count
        // After the 0x80 byte, pad with zeros until length ≡ 56 (mod 64), then 8 length bytes.
        let afterMarker = (used + 1) % 64
        let zeroCount = afterMarker <= 56 ? 56 - afterMarker : 120 - afterMarker
        var padding: [UInt8] = [0x80]
        padding.append(contentsOf: [UInt8](repeating: 0, count: zeroCount))
        var shift = 56
        while shift >= 0 {
            padding.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
            shift -= 8
        }
        update(bytes: padding)

        var digest: [UInt8] = []
        digest.reserveCapacity(32)
        for word in state {
            digest.append(UInt8(truncatingIfNeeded: word >> 24))
            digest.append(UInt8(truncatingIfNeeded: word >> 16))
            digest.append(UInt8(truncatingIfNeeded: word >> 8))
            digest.append(UInt8(truncatingIfNeeded: word))
        }
        return digest
    }

    mutating func finalizeHex() -> String {
        let digest = finalize()
        let hexDigits: [Character] = ["0", "1", "2", "3", "4", "5", "6", "7",
                                      "8", "9", "a", "b", "c", "d", "e", "f"]
        var result = ""
        result.reserveCapacity(64)
        for byte in digest {
            result.append(hexDigits[Int(byte >> 4)])
            result.append(hexDigits[Int(byte & 0x0f)])
        }
        return result
    }

    @inline(__always)
    private static func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
        return (x >> n) | (x << (32 - n))
    }

    /// Processes the 64-byte block starting at `offset` in `bytes`.
    private static func compress(_ h: inout [UInt32], _ bytes: [UInt8], _ offset: Int) {
        var w = [UInt32](repeating: 0, count: 64)
        for t in 0..<16 {
            let i = offset + t * 4
            let b0 = UInt32(bytes[i]) << 24
            let b1 = UInt32(bytes[i + 1]) << 16
            let b2 = UInt32(bytes[i + 2]) << 8
            let b3 = UInt32(bytes[i + 3])
            w[t] = b0 | b1 | b2 | b3
        }
        for t in 16..<64 {
            let x = w[t - 15]
            let y = w[t - 2]
            let s0 = rotr(x, 7) ^ rotr(x, 18) ^ (x >> 3)
            let s1 = rotr(y, 17) ^ rotr(y, 19) ^ (y >> 10)
            w[t] = w[t - 16] &+ s0 &+ w[t - 7] &+ s1
        }

        var a = h[0]
        var b = h[1]
        var c = h[2]
        var d = h[3]
        var e = h[4]
        var f = h[5]
        var g = h[6]
        var hh = h[7]

        for t in 0..<64 {
            let bigS1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ (~e & g)
            let t1 = hh &+ bigS1 &+ ch &+ k[t] &+ w[t]
            let bigS0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = bigS0 &+ maj
            hh = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = b
            b = a
            a = t1 &+ t2
        }

        h[0] = h[0] &+ a
        h[1] = h[1] &+ b
        h[2] = h[2] &+ c
        h[3] = h[3] &+ d
        h[4] = h[4] &+ e
        h[5] = h[5] &+ f
        h[6] = h[6] &+ g
        h[7] = h[7] &+ hh
    }
}
