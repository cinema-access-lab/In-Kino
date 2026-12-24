// SPDX-License-Identifier: Apache-2.0
import Foundation
import InKinoCore

/// A deterministic stand-in for a film soundtrack: tone bursts at random pitches over light noise,
/// like SyntheticSoundtrack.java (but with different random numbers).
public struct SyntheticSoundtrack {
    private struct Burst {
        let start: Double
        let length: Double
        let amplitude: Double
        let frequency: Double
    }

    /// SplitMix64: small, and the same on every platform.
    private struct Generator {
        var state: UInt64

        mutating func next() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
        }
    }

    public let durationSeconds: Double
    private let seed: UInt64
    private let bursts: [Burst]

    public init(seed: UInt64, durationSeconds: Double) {
        self.seed = seed
        self.durationSeconds = durationSeconds
        var random = Generator(state: seed)
        var bursts: [Burst] = []
        var time = 0.0
        while time < durationSeconds {
            bursts.append(
                Burst(
                    start: time, length: 0.08 + 0.32 * random.next(),
                    amplitude: 0.1 + 0.2 * random.next(), frequency: 300 + 3200 * random.next()))
            time += 0.05 + 0.15 * random.next()
        }
        self.bursts = bursts
    }

    /// Samples in -1...1, starting at `start` seconds, with uniform noise of the given level.
    public func render(from start: Double, seconds: Double, rate: Int, noise: Double = 0.02)
        -> [Float]
    {
        var random = Generator(state: seed &* 31 &+ UInt64(rate) &+ UInt64(start * 1000))
        var output = (0..<Int((seconds * Double(rate)).rounded())).map { _ in
            Float(noise * (2 * random.next() - 1))
        }
        for burst in bursts {
            let first = max(0, Int(((burst.start - start) * Double(rate)).rounded(.up)))
            let end = min(
                output.count,
                Int(((burst.start + burst.length - start) * Double(rate)).rounded(.up)))
            guard first < end else { continue }
            for index in first..<end {
                let time = start + Double(index) / Double(rate) - burst.start
                let envelope = 0.5 - 0.5 * cos(2 * .pi * time / burst.length)
                output[index] += Float(
                    burst.amplitude * envelope * sin(2 * .pi * burst.frequency * time))
            }
        }
        return output
    }

    /// The same as 16-bit samples, noisier, as a phone's microphone might deliver them.
    public func microphone(from start: Double, seconds: Double, rate: Int) -> [Int16] {
        render(from: start, seconds: seconds, rate: rate, noise: 0.06).map {
            Int16((max(-1, min(1, $0 * 0.5)) * 32767).rounded())
        }
    }

    /// The whole soundtrack as a .csref file, in the format the publisher produces.
    public func csref() -> Data {
        let landmarks = LandmarkExtractor.extract(
            render(from: 0, seconds: durationSeconds, rate: LandmarkExtractor.sampleRate))
        return Self.csref(landmarks, durationSeconds: durationSeconds)
    }

    public static func csref(_ landmarks: Landmarks, durationSeconds: Double) -> Data {
        let records = zip(landmarks.hashes, landmarks.times).sorted { $0 < $1 }
        var data = Data("CSRF".utf8)
        func append<T>(_ value: T) {
            withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
        }
        append(UInt32(1).littleEndian)
        append(durationSeconds.bitPattern.littleEndian)
        append(UInt32(records.count).littleEndian)
        for (hash, frame) in records {
            append(hash.littleEndian)
            append(frame.littleEndian)
        }
        append(CRC32.checksum(data).littleEndian)
        return data
    }
}
