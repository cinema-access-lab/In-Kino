// SPDX-License-Identifier: Apache-2.0
import XCTest

@testable import InKinoCore

/// The Python, Java, and Swift fingerprint code must agree on the files in shared/testdata.
final class SharedTestDataTests: XCTestCase {
    private static let folder = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("shared/testdata")

    private func rows(_ name: String) throws -> [[String]] {
        let file = Self.folder.appendingPathComponent(name)
        return try String(contentsOf: file, encoding: .utf8)
            .split(separator: "\n").dropFirst()
            .map { $0.split(separator: ",", omittingEmptySubsequences: false).map(String.init) }
    }

    private func pcm(_ name: String) throws -> [Int16] {
        try Data(contentsOf: Self.folder.appendingPathComponent(name)).withUnsafeBytes {
            $0.bindMemory(to: Int16.self).map(Int16.init(littleEndian:))
        }
    }

    func testLandmarksAndMatchesAreAsRecorded() throws {
        let matcher = LandmarkMatcher(
            reference: try FingerprintReference(
                contentsOf: Self.folder.appendingPathComponent("film.csref")))
        let cases = try rows("matches.csv")
        XCTAssertEqual(cases.count, 3)
        for expected in cases {
            let excerpt = expected[0]
            let samples = try pcm("\(excerpt).s16")
            let landmarks = LandmarkExtractor.extract(
                expected[1] == "44100"
                    ? LandmarkExtractor.downsample44100(samples)
                    : samples.map { Float($0) / 32768 })
            let records = try rows("\(excerpt).landmarks.csv")
            XCTAssertEqual(landmarks.times, records.map { Int32($0[0])! }, excerpt)
            XCTAssertEqual(landmarks.hashes, records.map { UInt32($0[1])! }, excerpt)

            let result = matcher.match(landmarks)
            XCTAssertEqual(result.matched, expected[2] == "true", excerpt)
            if result.matched {
                XCTAssertEqual(
                    result.queryStartSeconds, Double(expected[3])!, accuracy: 1e-6, excerpt)
            }
            XCTAssertEqual(result.bestVotes, Int(expected[4]), excerpt)
            XCTAssertEqual(result.secondVotes, Int(expected[5]), excerpt)
            XCTAssertEqual(result.usable, Int(expected[6]), excerpt)
        }
    }
}
