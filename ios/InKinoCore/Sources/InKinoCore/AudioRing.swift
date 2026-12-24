// SPDX-License-Identifier: Apache-2.0
import Foundation

/// Bounded buffer of recent microphone samples: the audio thread writes, the matcher copies.
public final class AudioRing: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public let samples: [Int16]
        /// Phone time, in seconds, at which the last sample was captured.
        public let endSeconds: Double
    }

    private let lock = NSLock()
    private var buffer: [Int16]
    private var tail = 0
    private var filled = 0
    private var endSeconds = 0.0

    public init(sampleRate: Int, historySeconds: Int) {
        buffer = [Int16](repeating: 0, count: sampleRate * historySeconds)
    }

    public func put(_ samples: UnsafeBufferPointer<Int16>, endSeconds: Double) {
        lock.lock()
        defer { lock.unlock() }
        for sample in samples {
            buffer[tail] = sample
            tail += 1
            if tail == buffer.count { tail = 0 }
        }
        filled = min(buffer.count, filled + samples.count)
        self.endSeconds = endSeconds
    }

    public func put(_ samples: [Int16], endSeconds: Double) {
        samples.withUnsafeBufferPointer { put($0, endSeconds: endSeconds) }
    }

    /// Forgets everything recorded so far, for example after an interruption left a gap.
    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        tail = 0
        filled = 0
    }

    /// The newest `count` samples, or nil when there aren't that many yet.
    public func recent(_ count: Int) -> Snapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard count > 0, count <= filled else { return nil }
        let start = (tail - count + buffer.count) % buffer.count
        let firstPart = min(count, buffer.count - start)
        var copy = Array(buffer[start..<(start + firstPart)])
        copy.append(contentsOf: buffer[0..<(count - firstPart)])
        return Snapshot(samples: copy, endSeconds: endSeconds)
    }
}
