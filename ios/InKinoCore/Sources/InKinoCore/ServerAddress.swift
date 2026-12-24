// SPDX-License-Identifier: Apache-2.0
import Foundation

/// The address of a catalogue server: http or https, a host, and at most a plain path, such as
/// "https://example.org/in-kino" for static hosting.
public struct ServerAddress: Equatable, Sendable {
    /// The Elephants Dream demo catalogue, built by the demo workflow for GitHub Pages.
    public static let demo = ServerAddress("https://cinema-access-lab.github.io/In-Kino")!

    /// Without a slash at the end.
    public let text: String

    public init?(_ input: String) {
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.hasSuffix("/") { text.removeLast() }
        guard let parts = URLComponents(string: text),
            let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
            let host = parts.host, !host.isEmpty,
            parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
            (0...65535).contains(parts.port ?? 0), Self.isPlain(parts.percentEncodedPath),
            parts.url != nil
        else { return nil }
        self.text = text
    }

    private static func isPlain(_ path: String) -> Bool {
        let allowed = "^(/[A-Za-z0-9._~-]+)*\\z"
        return path.range(of: allowed, options: .regularExpression) != nil
            && !path.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    /// `path` must start with a slash and contain only characters that are valid in a URL.
    public func url(_ path: String) -> URL {
        URL(string: text + path)!
    }
}
