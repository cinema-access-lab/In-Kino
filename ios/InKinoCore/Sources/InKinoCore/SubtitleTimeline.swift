// SPDX-License-Identifier: Apache-2.0
import Foundation

/// SRT and WebVTT subtitles, looked up by film position. Follows SubtitleTimeline.java: cue times
/// are used as they are, and content such as [MUSIC], speaker names, and dialogue dashes is kept.
public struct SubtitleTimeline: Sendable {
    public struct Cue: Equatable, Sendable {
        public let startMs: Int
        public let endMs: Int
        public let text: String
    }

    public enum ParseError: LocalizedError, Equatable {
        case tooLong
        case tooManyCues
        case noCues

        public var errorDescription: String? {
            switch self {
            case .tooLong: return "Subtitle file exceeds 4 million characters"
            case .tooManyCues: return "Subtitle file exceeds 50,000 cues"
            case .noCues: return "No valid SRT/WebVTT subtitle cues found"
            }
        }
    }

    private static let maxCharacters = 4_000_000
    private static let maxCues = 50_000

    // Digits and spaces are spelled out: NSRegularExpression's \d and \s also match characters
    // that the server and the Android app don't accept.
    private static let space = "[ \\t\\n\\u000B\\f\\r]"
    private static let blockSeparator = regex("\\n[ \\t]*\\n")
    private static let timeLine: NSRegularExpression = {
        let time = "(?:([0-9]{1,3}):)?([0-9]{2}):([0-9]{2})[,.]([0-9]{1,3})"
        return regex("^\(space)*\(time)\(space)*-->\(space)*\(time)(?:\(space)+.*)?$")
    }()
    private static let formatting = regex(
        "</?(?:i|b|u|font)(?:\(space)+[^>]*)?>", .caseInsensitive)

    private static func regex(
        _ pattern: String, _ options: NSRegularExpression.Options = []
    ) -> NSRegularExpression {
        // The patterns are constants, so a mistake would show up in the first test.
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    /// Ordered by start, then end.
    public let cues: [Cue]

    public init(contentsOf url: URL) throws {
        // No character takes more than four bytes.
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size > 4 * Self.maxCharacters
        {
            throw ParseError.tooLong
        }
        try self.init(text: String(decoding: Data(contentsOf: url), as: UTF8.self))
    }

    public init(text: String) throws {
        guard text.utf16.count <= Self.maxCharacters else { throw ParseError.tooLong }
        let normalized =
            text
            .replacingOccurrences(of: "\u{FEFF}", with: "", options: .literal)
            .replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
            .replacingOccurrences(of: "\r", with: "\n", options: .literal)
        var cues: [Cue] = []
        for block in Self.blocks(normalized) {
            guard let cue = Self.cue(block) else { continue }
            cues.append(cue)
            if cues.count > Self.maxCues { throw ParseError.tooManyCues }
        }
        guard !cues.isEmpty else { throw ParseError.noCues }
        // Cues with the same times keep their order in the file.
        self.cues = cues.enumerated().sorted {
            ($0.element.startMs, $0.element.endMs, $0.offset)
                < ($1.element.startMs, $1.element.endMs, $1.offset)
        }.map(\.element)
    }

    private static func blocks(_ text: String) -> [String] {
        let source = text as NSString
        var blocks: [String] = []
        var start = 0
        blockSeparator.enumerateMatches(
            in: text, range: NSRange(location: 0, length: source.length)
        ) { match, _, _ in
            guard let range = match?.range else { return }
            blocks.append(
                source.substring(with: NSRange(location: start, length: range.location - start)))
            start = range.location + range.length
        }
        blocks.append(source.substring(from: start))
        return blocks
    }

    /// The cue in a block, or nil for headers, notes, and anything malformed.
    private static func cue(_ block: String) -> Cue? {
        let lines = block.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let source = line as NSString
            guard
                let match = timeLine.firstMatch(
                    in: line, range: NSRange(location: 0, length: source.length))
            else { continue }
            let fields = (1...8).map { group -> String? in
                let range = match.range(at: group)
                return range.location == NSNotFound ? nil : source.substring(with: range)
            }
            guard let start = milliseconds(fields[0...3]), let end = milliseconds(fields[4...7]),
                end > start
            else { return nil }
            let text = lines[(index + 1)...].map(clean).filter { !$0.isEmpty }
            guard !text.isEmpty else { return nil }
            return Cue(startMs: start, endMs: end, text: text.joined(separator: "\n"))
        }
        return nil
    }

    /// Hours (which may be missing), minutes, seconds, and a fraction of one to three digits.
    private static func milliseconds(_ fields: ArraySlice<String?>) -> Int? {
        let parts = Array(fields)
        guard let minutes = parts[1].flatMap(Int.init), minutes < 60,
            let seconds = parts[2].flatMap(Int.init), seconds < 60,
            let digits = parts[3],
            let fraction = Int(digits.padding(toLength: 3, withPad: "0", startingAt: 0))
        else { return nil }
        let hours = parts[0].flatMap(Int.init) ?? 0
        return ((hours * 60 + minutes) * 60 + seconds) * 1000 + fraction
    }

    /// Removes inline formatting only, not speaker names, brackets, or dashes.
    private static func clean(_ line: String) -> String {
        let source = line as NSString
        let plain = formatting.stringByReplacingMatches(
            in: line, range: NSRange(location: 0, length: source.length), withTemplate: "")
        let replacements = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
            ("&nbsp;", " "),
        ]
        return replacements.reduce(plain) { text, replacement in
            text.replacingOccurrences(of: replacement.0, with: replacement.1, options: .literal)
        }.trimmingCharacters(in: CharacterSet(charactersIn: "\u{0}"..."\u{20}"))
    }

    /// The text to show at a film position, or "" when there is none. Overlapping cues are shown
    /// together.
    public func text(atMs filmMs: Int) -> String {
        cues.prefix { $0.startMs <= filmMs }
            .filter { filmMs < $0.endMs }
            .map(\.text)
            .joined(separator: "\n")
    }
}
