// SPDX-License-Identifier: Apache-2.0

/// Pairs of spectral peaks found in a piece of audio: when each pair starts, and its hash.
public struct Landmarks: Equatable, Sendable {
    /// STFT frame of the first peak of each pair, counted from the start of the audio.
    public var times: [Int32] = []
    public var hashes: [UInt32] = []

    public var count: Int { times.count }

    public init() {}
}
