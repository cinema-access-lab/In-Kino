// SPDX-License-Identifier: Apache-2.0
import Foundation

/// A film's fingerprint, read from a `.csref` version 1 file. The format is described in
/// docs/package-validation.md; keep this reader in step with FingerprintReference.java.
public struct FingerprintReference: Sendable {
    public enum ReadError: LocalizedError, Equatable {
        case tooLarge
        case notCsref
        case unsupportedVersion(UInt32)
        case invalidHeader
        case wrongSize
        case checksumMismatch
        case invalidRecords

        public var errorDescription: String? {
            switch self {
            case .tooLarge: return "Reference too large (40 MB limit)"
            case .notCsref: return "Not an In-Kino .csref file"
            case .unsupportedVersion(let version): return "Unsupported .csref version \(version)"
            case .invalidHeader: return "Invalid duration or landmark count"
            case .wrongSize: return "Incorrect .csref file size"
            case .checksumMismatch: return "Fingerprint checksum mismatch"
            case .invalidRecords: return "Invalid hash ordering or timestamp"
            }
        }
    }

    public static let maxBytes = 40_000_024
    private static let maxLandmarks: UInt32 = 5_000_000
    private static let maxDurationSeconds = 43200.0

    public let durationSeconds: Double
    /// Sorted in ascending order.
    public let hashes: [UInt32]
    /// The frame of the landmark at the same index in `hashes`.
    public let frames: [Int32]

    public init(contentsOf url: URL) throws {
        // Check the size first, so that a wrongly chosen film file isn't read into memory.
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size > Self.maxBytes
        {
            throw ReadError.tooLarge
        }
        try self.init(data: Data(contentsOf: url))
    }

    public init(data: Data) throws {
        guard data.count <= Self.maxBytes else { throw ReadError.tooLarge }
        guard data.count >= 24, data.starts(with: Array("CSRF".utf8)) else {
            throw ReadError.notCsref
        }
        let parsed = try data.withUnsafeBytes { raw -> (Double, [UInt32], [Int32]) in
            func word(_ offset: Int) -> UInt32 {
                UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
            }
            let version = word(4)
            guard version == 1 else { throw ReadError.unsupportedVersion(version) }
            let duration = Double(
                bitPattern: UInt64(
                    littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self)))
            let count = word(16)
            guard count >= 1, count <= Self.maxLandmarks, duration.isFinite, duration > 0,
                duration <= Self.maxDurationSeconds
            else { throw ReadError.invalidHeader }
            guard raw.count == 24 + Int(count) * 8 else { throw ReadError.wrongSize }
            let body = UnsafeRawBufferPointer(rebasing: raw[0..<(raw.count - 4)])
            guard CRC32.checksum(body) == word(raw.count - 4) else {
                throw ReadError.checksumMismatch
            }
            var hashes = [UInt32]()
            var frames = [Int32]()
            hashes.reserveCapacity(Int(count))
            frames.reserveCapacity(Int(count))
            var previous: UInt32 = 0
            for index in 0..<Int(count) {
                let hash = word(20 + index * 8)
                let frame = Int32(bitPattern: word(24 + index * 8))
                guard hash >= previous, frame >= 0 else { throw ReadError.invalidRecords }
                previous = hash
                hashes.append(hash)
                frames.append(frame)
            }
            return (duration, hashes, frames)
        }
        (durationSeconds, hashes, frames) = parsed
    }

    /// The index of the first landmark whose hash is not below `hash`.
    func lowerBound(_ hash: UInt32) -> Int {
        var low = 0
        var high = hashes.count
        while low < high {
            let middle = (low + high) / 2
            if hashes[middle] < hash { low = middle + 1 } else { high = middle }
        }
        return low
    }
}

/// The CRC-32 used by zip and zlib.
public enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in
            value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
        }
    }

    public static func checksum(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
        table.withUnsafeBufferPointer { table in
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in bytes {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
            return crc ^ 0xFFFF_FFFF
        }
    }

    public static func checksum(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { checksum($0) }
    }
}
