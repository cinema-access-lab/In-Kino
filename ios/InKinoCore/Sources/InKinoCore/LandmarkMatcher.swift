// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Finds where in the film a piece of audio comes from. Uses the same votes and thresholds as
/// shared/fingerprint_lab.py and LandmarkMatcher.java.
public struct LandmarkMatcher: Sendable {
    public struct Result: Equatable, Sendable {
        public var matched = false
        /// Film time at the start of the audio. Only meaningful when `matched` is true.
        public var queryStartSeconds = 0.0
        public var bestVotes = 0
        public var secondVotes = 0
        public var usable = 0
        public var queryCount = 0
        public var ratio = 0.0
        public var reason = ""

        public init() {}
    }

    public static let frameSeconds = 256.0 / 11025.0
    /// Hashes that occur more often than this in the film say nothing about the position.
    private static let maxOccurrences = 100

    public let reference: FingerprintReference

    public init(reference: FingerprintReference) {
        self.reference = reference
    }

    public func match(_ query: Landmarks) -> Result {
        var result = Result()
        result.queryCount = query.count
        guard query.count >= 8 else {
            result.reason = "Too few landmarks"
            return result
        }
        var votes: [Int: Int] = [:]
        for (time, hash) in zip(query.times, query.hashes) {
            let first = reference.lowerBound(hash)
            var end = first
            while end < reference.hashes.count, reference.hashes[end] == hash,
                end - first <= Self.maxOccurrences
            {
                end += 1
            }
            guard end > first, end - first <= Self.maxOccurrences else { continue }
            result.usable += 1
            for index in first..<end {
                let offset = Double(reference.frames[index] - time) / 4
                votes[Int(offset.rounded(.toNearestOrEven)), default: 0] += 1
            }
        }
        guard !votes.isEmpty else {
            result.reason = "No shared landmarks"
            return result
        }

        func support(_ bin: Int) -> Int {
            votes[bin - 1, default: 0] + votes[bin, default: 0] + votes[bin + 1, default: 0]
        }
        // Go through the bins in order: neighbouring bins often tie, and the result must not
        // depend on the dictionary's order.
        let bins = votes.keys.sorted()
        var bestBin = 0
        result.bestVotes = -1
        for bin in bins where support(bin) > result.bestVotes {
            result.bestVotes = support(bin)
            bestBin = bin
        }
        result.secondVotes =
            bins.filter { abs($0 - bestBin) > 16 }.map(support).max() ?? 0
        result.ratio = Double(result.bestVotes) / Double(max(1, result.secondVotes))
        result.matched =
            result.bestVotes >= 18 && result.ratio >= 1.6
            && Double(result.bestVotes) >= Double(result.usable) * 0.05
        result.queryStartSeconds = Double(bestBin * 4) * Self.frameSeconds
        result.reason = result.matched ? "Match" : "Ambiguous / weak"
        return result
    }
}
