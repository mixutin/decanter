import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One installable Wine build.
public struct RuntimeRelease: Codable, Hashable, Identifiable, Sendable {
    public var id: String          // e.g. "wine-stable-10.0"
    public var name: String        // "Wine Stable 10.0"
    public var version: String
    public var channel: String     // "stable" | "devel" | "staging" | "crossover"
    public var downloadURL: URL
    public var sizeBytes: Int64?
    public var sha256: String?

    public init(id: String, name: String, version: String, channel: String, downloadURL: URL,
                sizeBytes: Int64? = nil, sha256: String? = nil) {
        self.id = id
        self.name = name
        self.version = version
        self.channel = channel
        self.downloadURL = downloadURL
        self.sizeBytes = sizeBytes
        self.sha256 = sha256
    }
}

/// Holds a URLSession so `RuntimeCatalog` can stay a `Sendable` struct on every platform.
final class URLSessionBox: @unchecked Sendable {
    let session: URLSession
    init(_ session: URLSession) { self.session = session }
}

/// Lists installable Wine builds from the open-source macOS builds at
/// https://github.com/Gcenx/macOS_Wine_builds.
public struct RuntimeCatalog: Sendable {
    public static let releasesAPIURL =
        URL(string: "https://api.github.com/repos/Gcenx/macOS_Wine_builds/releases?per_page=100")!

    private let box: URLSessionBox

    public init(session: URLSession = .shared) {
        self.box = URLSessionBox(session)
    }

    /// Lists installable builds, newest first.
    public func fetchReleases() async throws -> [RuntimeRelease] {
        var request = URLRequest(url: RuntimeCatalog.releasesAPIURL)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Decanter", forHTTPHeaderField: "User-Agent")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        // Anonymous GitHub API calls are limited to 60 an hour per IP address. A token raises
        // that; it is only ever sent to api.github.com over HTTPS (releasesAPIURL is a constant).
        if let token = RuntimeCatalog.gitHubToken(from: ProcessInfo.processInfo.environment) {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let session = box.session

        let body: Data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let task = session.dataTask(with: request) { data, response, error in
                if let error = error {
                    continuation.resume(throwing: DecanterError.downloadFailed(error.localizedDescription))
                    return
                }
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    continuation.resume(throwing: DecanterError.downloadFailed(
                        RuntimeCatalog.describeFailure(status: http.statusCode,
                                                       remaining: http.value(forHTTPHeaderField: "X-RateLimit-Remaining"))))
                    return
                }
                guard let data = data else {
                    continuation.resume(throwing: DecanterError.downloadFailed("Empty response from GitHub API"))
                    return
                }
                continuation.resume(returning: data)
            }
            task.resume()
        }
        return try RuntimeCatalog.parseGitHubReleases(body)
    }

    /// GITHUB_TOKEN or GH_TOKEN from the environment, if set to something token-shaped.
    static func gitHubToken(from environment: [String: String]) -> String? {
        for key in ["GITHUB_TOKEN", "GH_TOKEN"] {
            if let raw = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty, raw.count <= 512,
               raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" || $0 == ".") }) {
                return raw
            }
        }
        return nil
    }

    static func describeFailure(status: Int, remaining: String?) -> String {
        if (status == 403 || status == 429) && remaining == "0" {
            return "GitHub's hourly limit for anonymous requests was reached. Try again later, or set GITHUB_TOKEN to a GitHub token (no scopes needed)."
        }
        if status == 403 || status == 429 {
            return "GitHub refused the request (HTTP \(status)), probably rate limiting. Try again later, or set GITHUB_TOKEN."
        }
        return "GitHub API returned HTTP \(status)"
    }

    /// Pure parser used by fetchReleases (tested offline with fixture JSON).
    ///
    /// Accepts assets named `wine-(stable|devel|staging)-<version>-macos-x64.tar.xz` (Wine 11+)
    /// or `...-osx64.tar.xz` (older), and `wine-crossover-<version>-…` (channel "crossover"), where `<version>` starts
    /// with a digit and contains no "-". Draft releases are skipped; duplicates (same id) keep the
    /// first occurrence. Result is sorted by version descending, then channel.
    public static func parseGitHubReleases(_ data: Data) throws -> [RuntimeRelease] {
        let releases: [GitHubRelease]
        do {
            releases = try JSONDecoder().decode([GitHubRelease].self, from: data)
        } catch {
            throw DecanterError.invalidFile("Unexpected response from the GitHub releases API.")
        }

        var seen = Set<String>()
        var collected: [RuntimeRelease] = []
        for release in releases {
            if release.draft == true { continue }
            for asset in release.assets ?? [] {
                guard let assetName = asset.name,
                      let parsed = parseAssetName(assetName),
                      let urlString = asset.browserDownloadURL,
                      let url = URL(string: urlString),
                      // Only HTTPS downloads are ever offered (Downloader refuses the rest anyway).
                      url.scheme?.lowercased() == "https" else { continue }
                let id = "wine-\(parsed.channel)-\(parsed.version)"
                if !seen.insert(id).inserted { continue }
                collected.append(RuntimeRelease(
                    id: id,
                    name: displayName(channel: parsed.channel, version: parsed.version),
                    version: parsed.version,
                    channel: parsed.channel,
                    downloadURL: url,
                    sizeBytes: asset.size,
                    sha256: sha256(fromDigest: asset.digest)))
            }
        }

        let indexed = Array(collected.enumerated())
        let sorted = indexed.sorted { (lhs: (offset: Int, element: RuntimeRelease),
                                       rhs: (offset: Int, element: RuntimeRelease)) -> Bool in
            let cmp = RuntimeDiscovery.compareVersions(lhs.element.version, rhs.element.version)
            if cmp != 0 { return cmp > 0 }
            let lr = channelRank(lhs.element.channel)
            let rr = channelRank(rhs.element.channel)
            if lr != rr { return lr < rr }
            return lhs.offset < rhs.offset
        }
        return sorted.map { $0.element }
    }

    static let channels: [String] = ["stable", "devel", "staging", "crossover"]

    static func channelRank(_ channel: String) -> Int {
        return channels.firstIndex(of: channel) ?? channels.count
    }

    /// "wine-stable-11.0_1-macos-x64.tar.xz" → ("stable", "11.0_1"); nil when the name does not match.
    static func parseAssetName(_ name: String) -> (channel: String, version: String)? {
        let prefix = "wine-"
        // Upstream switched from "-osx64" to "-macos-x64" with Wine 11; accept both.
        guard let suffix = ["-macos-x64.tar.xz", "-osx64.tar.xz"].first(where: { name.hasSuffix($0) }),
              name.hasPrefix(prefix),
              name.count > prefix.count + suffix.count else { return nil }
        let middle = String(name.dropFirst(prefix.count).dropLast(suffix.count))
        guard let dash = middle.firstIndex(of: "-") else { return nil }
        let channel = String(middle[middle.startIndex..<dash])
        let version = String(middle[middle.index(after: dash)...])
        guard channels.contains(channel) else { return nil }
        guard let first = version.first, first.isASCII, first.isNumber else { return nil }
        // Versions look like "11.0", "11.23" or "11.0_1" (a rebuild); allow nothing else.
        guard version.allSatisfy({ $0.isASCII && ($0.isNumber || $0.isLetter || $0 == "." || $0 == "_") }) else { return nil }
        return (channel: channel, version: version)
    }

    static func displayName(channel: String, version: String) -> String {
        switch channel {
        case "stable": return "Wine Stable \(version)"
        case "devel": return "Wine Devel \(version)"
        case "staging": return "Wine Staging \(version)"
        case "crossover": return "Wine CX \(version)"
        default: return "Wine \(version)"
        }
    }

    /// GitHub's asset `digest` field, "sha256:<hex>" → "<hex>" (lowercase). Other algorithms → nil.
    static func sha256(fromDigest digest: String?) -> String? {
        guard let digest = digest else { return nil }
        let trimmed = digest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefix = "sha256:"
        guard trimmed.hasPrefix(prefix) else { return nil }
        let hex = String(trimmed.dropFirst(prefix.count))
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit }) else { return nil }
        return hex
    }
}

private struct GitHubRelease: Decodable {
    var tagName: String?
    var draft: Bool?
    var prerelease: Bool?
    var assets: [GitHubAsset]?

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case draft
        case prerelease
        case assets
    }
}

private struct GitHubAsset: Decodable {
    var name: String?
    var browserDownloadURL: String?
    var size: Int64?
    var digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
        case digest
    }
}
