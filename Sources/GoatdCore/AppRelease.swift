import Foundation

/// A released version number, such as 0.3.0.
///
/// Updates compare this and not the build number, which is not part of what GitHub
/// says about a release.
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    private let parts: [Int]
    public let description: String

    /// Accepts a release tag too, which has a v in front. Nil for anything that is
    /// not plain numbers, so a test build such as 1.0-beta is never offered.
    public init?(_ text: String) {
        let number = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let pieces = number.split(separator: ".", omittingEmptySubsequences: false)
        let parts = pieces.compactMap { $0.allSatisfy(\.isASCIIDigit) ? Int($0) : nil }
        guard !parts.isEmpty, parts.count == pieces.count else { return nil }
        self.parts = parts
        description = number
    }

    private static func compare(_ a: Self, _ b: Self) -> Int {
        for index in 0..<max(a.parts.count, b.parts.count) {
            let left = index < a.parts.count ? a.parts[index] : 0, right = index < b.parts.count ? b.parts[index] : 0
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }

    public static func < (a: Self, b: Self) -> Bool { compare(a, b) < 0 }
    /// 1.0 and 1.0.0 are the same version.
    public static func == (a: Self, b: Self) -> Bool { compare(a, b) == 0 }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}

/// The newest Goatd on GitHub, read from its answer about the latest release.
public struct AppRelease: Equatable, Sendable {
    public static let feed = URL(string: "https://api.github.com/repos/megalath/goatd/releases/latest")!
    static let downloads = "https://github.com/megalath/goatd/releases/download/"

    public let version: AppVersion
    public let installer: URL

    public enum Unusable: Error { case version, installer }

    /// Throws when the release has no installer yet, or one that is not from this repository.
    public init(github data: Data) throws {
        struct Answer: Decodable {
            struct Asset: Decodable { let name: String, browser_download_url: String }
            let tag_name: String, assets: [Asset]
        }
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        guard let version = AppVersion(answer.tag_name) else { throw Unusable.version }
        guard let asset = answer.assets.first(where: { $0.name == "Goatd.dmg" }),
              asset.browser_download_url.hasPrefix(Self.downloads),
              let installer = URL(string: asset.browser_download_url) else { throw Unusable.installer }
        self.version = version
        self.installer = installer
    }
}
