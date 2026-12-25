// SPDX-License-Identifier: Apache-2.0
import XCTest

@testable import InKinoCore

/// Lock, seek, holdover, and gradual correction, with the same cases as SyncClockTest.java.
/// Observations are (film seconds, phone seconds). See docs/sync-correction.md for the rules.
final class SyncClockTests: XCTestCase {
    private func clock(_ duration: Double, _ observations: [(Double, Double)]) -> SyncClock {
        var clock = SyncClock(duration: duration)
        for (film, phone) in observations { clock.observe(film: film, at: phone) }
        return clock
    }

    private func assertEstimate(
        _ clock: SyncClock, _ now: Double, _ expected: Double, accuracy: Double = 1e-4,
        line: UInt = #line
    ) {
        XCTAssertEqual(clock.estimate(now) ?? .nan, expected, accuracy: accuracy, line: line)
    }

    func testLockNeedsTwoConsistentObservations() {
        var clock = SyncClock(duration: 150)
        XCTAssertEqual(clock.state(99), .searching)
        clock.observe(film: 38, at: 100)
        XCTAssertEqual(clock.state(100), .verifying)
        XCTAssertFalse(clock.state(100).hasVerifiedOrigin)
        XCTAssertNil(clock.estimate(100))
        clock.observe(film: 40, at: 102)
        XCTAssertEqual(clock.state(102), .locked)
        XCTAssertEqual(clock.lockGeneration, 1)
    }

    func testSeekNeedsConfirmation() {
        var clock = clock(150, [(36, 98), (38, 100), (80, 104)])
        XCTAssertEqual(clock.state(104), .seekCandidate)
        XCTAssertTrue(clock.state(104).hasVerifiedOrigin)
        XCTAssertTrue(clock.state(104).defersCorrection)
        clock.observe(film: 82, at: 106)
        XCTAssertEqual(clock.state(106), .locked)
        assertEstimate(clock, 106, 82)
    }

    func testHoldoverKeepsAMonotonicClockIndefinitely() {
        let clock = clock(150, [(78, 102), (80, 104)])
        XCTAssertEqual(clock.state(113), .holdover)
        XCTAssertTrue(clock.state(113).hasVerifiedOrigin)
        XCTAssertTrue(clock.state(113).defersCorrection)
        XCTAssertEqual(clock.state(3600), .holdover)
        assertEstimate(clock, 140, 116)
        assertEstimate(clock, 3600, 150)
    }

    func testUnconfirmedJumpDuringHoldoverDoesNotMoveTheClock() {
        var clock = clock(150, [(78, 102), (80, 104), (125, 141)])
        XCTAssertEqual(clock.state(141), .holdover)
        assertEstimate(clock, 141, 117)
        clock.observe(film: 127, at: 143)
        XCTAssertEqual(clock.state(143), .locked)
        assertEstimate(clock, 143, 127)
        XCTAssertEqual(clock.lockGeneration, 2)
    }

    func testSmallPositiveOffsetIsSlewedAtMostHalfAPercent() {
        var clock = clock(1000, [(30, 100), (32, 102), (34.3, 104)])
        assertEstimate(clock, 104, 34, accuracy: 1e-6)
        clock.observe(film: 36.3, at: 106)
        XCTAssertEqual(clock.lastAction, .slew)
        XCTAssertEqual(clock.lockGeneration, 1, "a slew is not a jump")
        assertEstimate(clock, 106, 36, accuracy: 1e-6)
        XCTAssertEqual(clock.playbackRate(106), 1.005, accuracy: 1e-6)
        assertEstimate(clock, 116, 46.05)
        assertEstimate(clock, 166, 96.3)
        XCTAssertEqual(clock.playbackRate(166), 1)
    }

    func testIsolatedFalseMatchIsIgnoredButConfirmedSeekJumps() {
        var clock = clock(1000, [(30, 100), (32, 102), (34.3, 104), (36.3, 106), (90, 171)])
        assertEstimate(clock, 171, 101.3)
        clock.observe(film: 92, at: 173)
        XCTAssertEqual(clock.lockGeneration, 2)
        assertEstimate(clock, 173, 92)
        XCTAssertEqual(clock.playbackRate(173), 1)
    }

    func testSmallNegativeOffsetIsSlewedWithoutSteppingBack() {
        let clock = clock(1000, [(20, 10), (22, 12), (23.7, 14), (25.7, 16)])
        XCTAssertEqual(clock.lastAction, .slew)
        assertEstimate(clock, 16, 26, accuracy: 1e-6)
        XCTAssertEqual(clock.playbackRate(16), 0.995, accuracy: 1e-6)
        assertEstimate(clock, 76, 85.7)
    }

    func testJitterBelowOneHundredMillisecondsIsIgnored() {
        let clock = clock(1000, [(10, 10), (12, 12), (14.055, 14)])
        XCTAssertEqual(clock.lastAction, .withinTolerance)
        assertEstimate(clock, 14, 14)
    }
}
