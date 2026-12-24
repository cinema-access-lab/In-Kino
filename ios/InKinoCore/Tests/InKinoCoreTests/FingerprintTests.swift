// SPDX-License-Identifier: Apache-2.0
import InKinoTestSupport
import XCTest

@testable import InKinoCore

final class FingerprintTests: XCTestCase {
    private static let film = SyntheticSoundtrack(seed: 712, durationSeconds: 60)
    private static let csref = film.csref()

    func testValidFileIsRead() throws {
        let reference = try FingerprintReference(data: Self.csref)
        XCTAssertEqual(reference.durationSeconds, 60)
        XCTAssertEqual(reference.hashes.count, (Self.csref.count - 24) / 8)
        XCTAssertGreaterThan(reference.hashes.count, 500)
    }

    func testDamagedFilesAreRejected() {
        func assertRejected(
            _ expected: FingerprintReference.ReadError, line: UInt = #line,
            _ change: (inout Data) -> Void
        ) {
            var data = Self.csref
            change(&data)
            XCTAssertThrowsError(try FingerprintReference(data: data), line: line) {
                XCTAssertEqual($0 as? FingerprintReference.ReadError, expected, line: line)
            }
        }
        assertRejected(.checksumMismatch) { $0[30] ^= 1 }
        assertRejected(.notCsref) { $0[0] = 0 }
        assertRejected(.notCsref) { $0 = Data() }
        assertRejected(.unsupportedVersion(2)) { $0[4] = 2 }
        assertRejected(.wrongSize) { $0.removeLast() }
    }

    func testUnsortedHashesAreRejected() {
        var landmarks = Landmarks()
        landmarks.hashes = [1, 2]
        landmarks.times = [5, 6]
        var data = SyntheticSoundtrack.csref(landmarks, durationSeconds: 10)
        data[20] = 9
        let checksum = CRC32.checksum(data.dropLast(4))
        data.replaceSubrange((data.count - 4)..., with: withUnsafeBytes(of: checksum) { Data($0) })
        XCTAssertThrowsError(try FingerprintReference(data: data)) {
            XCTAssertEqual($0 as? FingerprintReference.ReadError, .invalidRecords)
        }
    }

    func testMicrophoneExcerptMatchesAtItsPosition() throws {
        let matcher = LandmarkMatcher(reference: try FingerprintReference(data: Self.csref))
        let heard = Self.film.microphone(from: 37, seconds: 8, rate: 44100)
        let result = matcher.match(
            LandmarkExtractor.extract(LandmarkExtractor.downsample44100(heard)))
        XCTAssertTrue(result.matched, result.reason)
        XCTAssertEqual(result.queryStartSeconds, 37, accuracy: 0.35)
    }

    func testOtherFilmAndSilenceDoNotMatch() throws {
        let matcher = LandmarkMatcher(reference: try FingerprintReference(data: Self.csref))
        let other = SyntheticSoundtrack(seed: 9001, durationSeconds: 60)
            .microphone(from: 37, seconds: 8, rate: 44100)
        for samples in [other, [Int16](repeating: 0, count: 8 * 44100), []] {
            let landmarks = LandmarkExtractor.extract(LandmarkExtractor.downsample44100(samples))
            XCTAssertFalse(matcher.match(landmarks).matched)
        }
    }

    func testRingReturnsNewestSamplesInOrder() {
        let ring = AudioRing(sampleRate: 50, historySeconds: 2)
        XCTAssertNil(ring.recent(1))
        ring.put((0..<70).map(Int16.init), endSeconds: 1)
        ring.put((70..<130).map(Int16.init), endSeconds: 2.5)
        let snapshot = ring.recent(80)
        XCTAssertEqual(snapshot?.samples, (50..<130).map(Int16.init))
        XCTAssertEqual(snapshot?.endSeconds, 2.5)
        XCTAssertNil(ring.recent(101))
        ring.clear()
        XCTAssertNil(ring.recent(1))
    }
}
